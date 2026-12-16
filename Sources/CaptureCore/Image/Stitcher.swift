import CoreGraphics
import Foundation

/// One frame of the scrolling area: 4 bytes per pixel, rows tightly packed.
public struct StitchFrame: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4, "a frame is width × height × 4 bytes")
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

/// What one frame did to the stitched image.
public enum StitchOutcome: Equatable, Sendable {
    /// The first frame.
    case started
    /// The content moved up by this many rows, which were added.
    case appended(Int)
    /// Nothing moved (or something changed in place, like a blinking caret).
    case unchanged
    /// The content moved down: already captured, so nothing is added.
    case scrolledBack
    /// The frame doesn't overlap the last one: scrolled further than the area between frames.
    case lost
    /// The image is as tall as an upload may be; nothing more is added.
    case reachedLimit
}

/// Stitches frames of a scrolling area into one tall image.
///
/// Each frame is matched to the last accepted one by row hashes: rows that moved vote for how far
/// they moved, and the winning offset must then line up across the whole overlap. Bottom rows that
/// didn't move with the content (a sticky footer or composer, even a translucent one) are kept
/// once, below the content, and the new rows go above them. Sticky rows at the top stay where the
/// first frame put them, since content is only ever added at the bottom.
///
/// The output is `body + footer`: `body` holds the content up to the last accepted frame's row
/// `height - footerRows`, and `footer` is that frame's bottom `footerRows` rows.
public final class Stitcher {
    static let maxSide = 20_000
    static let maxPixels = 50_000_000
    /// A row seen more often than this in the last frame is too common to say where content moved.
    static let maxRepeats = 3
    static let minVotes = 4
    static let minAgreement = 0.5
    /// Of the rows with something in them, this share must line up at the chosen offset.
    static let minOverlapAgreement = 0.8
    /// Up to this share of the rows with something in them may change without any movement before the frame counts as lost.
    static let inPlaceShare = 0.25

    /// The tallest image an upload may be at this width (20,000 px, or less to stay under 50 MP).
    static func maxHeight(forWidth width: Int) -> Int {
        min(maxSide, maxPixels / max(width, 1))
    }

    public let width: Int
    public let frameHeight: Int
    let maxHeight: Int
    public private(set) var hasGap = false
    public private(set) var reachedLimit = false

    private let rowBytes: Int
    private var body: [UInt8] = []
    private var footer: [UInt8] = []
    private var footerRows = 0
    private var last: StitchFrame?
    private var lastHashes: [UInt64] = []
    private var lastUniform: [Bool] = []

    public init(width: Int, height: Int) {
        self.width = width
        frameHeight = height
        rowBytes = width * 4
        maxHeight = Self.maxHeight(forWidth: width)
    }

    public var height: Int { (body.count + footer.count) / max(rowBytes, 1) }
    /// The stitched rows (tests compare them; the app uses `pngData`).
    var pixels: [UInt8] { body + footer }

    @discardableResult
    public func add(_ frame: StitchFrame) -> StitchOutcome {
        precondition(frame.width == width && frame.height == frameHeight, "every frame is the area's size")
        if reachedLimit { return .reachedLimit }
        let hashes = rowHashes(frame)
        let uniform = (0..<frameHeight).map { isUniform(frame, row: $0) }
        guard last != nil else {
            accept(frame, hashes: hashes, uniform: uniform)
            // Reserved once: large allocations are mapped lazily, and growing by copying a
            // 200 MB array mid-scroll would stall the stitching queue and drop frames.
            body.reserveCapacity(maxHeight * rowBytes)
            body.append(contentsOf: frame.pixels.prefix(min(frameHeight, maxHeight) * rowBytes))
            if frameHeight >= maxHeight { reachedLimit = true }
            return .started
        }
        let h = frameHeight
        let isStatic = (0..<h).map { hashes[$0] == lastHashes[$0] }
        if !isStatic.contains(false) { return .unchanged }

        guard let (d, f) = placement(hashes, uniform: uniform, isStatic: isStatic) else {
            // Count only rows with something in them (in either frame): on a mostly blank page,
            // blank rows match anywhere and would hide that the content has gone.
            var informative = 0, changed = 0
            for i in 0..<h where !uniform[i] || !lastUniform[i] {
                informative += 1
                if !isStatic[i] { changed += 1 }
            }
            if Double(changed) <= Self.inPlaceShare * Double(max(informative, 1)) { return .unchanged }
            hasGap = true
            return .lost
        }
        if d < 0 {
            hasGap = false
            return .scrolledBack
        }

        let edge = max(f, footerRows)
        let start = h - edge - d
        guard start >= 0 else {
            hasGap = true
            return .lost
        }
        hasGap = false
        let heightBefore = height

        // Rows that turned out to be footer were counted as content: take them back off.
        body.removeLast(min((edge - footerRows) * rowBytes, body.count))
        let before = body.count / rowBytes
        let newRows = h - f - start
        let take = max(0, min(newRows, maxHeight - before - f))
        frame.pixels.withUnsafeBufferPointer { px in
            body.append(contentsOf: px[(start * rowBytes) ..< ((start + take) * rowBytes)])
            footer = Array(px[((h - f) * rowBytes) ..< (h * rowBytes)])
        }
        footerRows = f
        accept(frame, hashes: hashes, uniform: uniform)
        if take < newRows || height >= maxHeight {
            reachedLimit = true
            return .reachedLimit
        }
        return .appended(height - heightBefore)
    }

    private func accept(_ frame: StitchFrame, hashes: [UInt64], uniform: [Bool]) {
        last = frame
        lastHashes = hashes
        lastUniform = uniform
    }

    /// How far the content moved up (negative: down) and how many bottom rows are a footer, or nil
    /// when the frame can't be placed. Rows that moved vote for an offset; the winner must then
    /// agree with the last frame across the whole overlap, so one repeated element can't place it.
    private func placement(_ hashes: [UInt64], uniform: [Bool], isStatic: [Bool]) -> (offset: Int, footer: Int)? {
        let h = frameHeight
        var positions: [UInt64: [Int]] = [:]
        for (j, hash) in lastHashes.enumerated() { positions[hash, default: []].append(j) }
        var eligible: [Int] = []
        var votes: [Int: Int] = [:]
        for i in 0..<h where !isStatic[i] && !uniform[i] {
            guard let found = positions[hashes[i]] else {
                eligible.append(i)
                continue
            }
            guard found.count <= Self.maxRepeats else { continue }
            eligible.append(i)
            for j in found where j != i { votes[j - i, default: 0] += 1 }
        }
        let ranked = votes.sorted { $0.value != $1.value ? $0.value > $1.value : abs($0.key) < abs($1.key) }
        for (d, count) in ranked {
            guard count >= Self.minVotes else { return nil }
            let candidates = eligible.lazy.filter { $0 + d >= 0 && $0 + d < h }.count
            guard Double(count) >= Self.minAgreement * Double(max(candidates, 1)) else { continue }
            let f = d > 0 ? footerRows(movedBy: d, hashes) : 0
            if overlapAgrees(d, footer: f, hashes, uniform: uniform, isStatic: isStatic) { return (d, f) }
        }
        return nil
    }

    /// The last frame's bottom rows that didn't move up with the content: a sticky footer, opaque
    /// or translucent (its rows change as content passes under it), or a fade above a composer.
    private func footerRows(movedBy d: Int, _ hashes: [UInt64]) -> Int {
        var f = 0
        while frameHeight - 1 - f - d >= 0, lastHashes[frameHeight - 1 - f] != hashes[frameHeight - 1 - f - d] { f += 1 }
        return f
    }

    /// Whether the frame, shifted by `d`, matches the last one wherever either has something in it,
    /// leaving out rows that didn't move (a sticky header) and the footer.
    private func overlapAgrees(_ d: Int, footer f: Int, _ hashes: [UInt64], uniform: [Bool], isStatic: [Bool]) -> Bool {
        let h = frameHeight
        var agree = 0, disagree = 0
        for i in max(0, -d) ..< max(max(0, -d), h - f - max(d, 0)) where !isStatic[i] && (!uniform[i] || !lastUniform[i + d]) {
            if hashes[i] == lastHashes[i + d] { agree += 1 } else { disagree += 1 }
        }
        return agree >= Self.minVotes && Double(agree) >= Self.minOverlapAgreement * Double(agree + disagree)
    }

    private func rowHashes(_ frame: StitchFrame) -> [UInt64] {
        frame.pixels.withUnsafeBytes { raw in
            (0..<frameHeight).map { row in
                var hash: UInt64 = 0xCBF2_9CE4_8422_2325
                let base = row * rowBytes
                var k = 0
                while k + 8 <= rowBytes {
                    hash = (hash ^ raw.loadUnaligned(fromByteOffset: base + k, as: UInt64.self)) &* 0x100_0000_01B3
                    k += 8
                }
                while k < rowBytes {
                    hash = (hash ^ UInt64(raw[base + k])) &* 0x100_0000_01B3
                    k += 1
                }
                return hash
            }
        }
    }

    /// Every pixel in the row is the same colour: it matches at any offset, so it can't vote.
    private func isUniform(_ frame: StitchFrame, row: Int) -> Bool {
        frame.pixels.withUnsafeBytes { raw in
            let base = row * rowBytes
            let first = raw.loadUnaligned(fromByteOffset: base, as: UInt32.self)
            var k = 4
            while k < rowBytes {
                if raw.loadUnaligned(fromByteOffset: base + k, as: UInt32.self) != first { return false }
                k += 4
            }
            return true
        }
    }

    /// The whole stitched image. Frames from ScreenCaptureKit are BGRA, the default.
    func image() -> CGImage? {
        // One copy into Data (not body + footer, then Data): the image can be 200 MB.
        var data = Data(capacity: body.count + footer.count)
        data.append(contentsOf: body)
        data.append(contentsOf: footer)
        return Self.makeImage(data, width: width, height: height)
    }

    /// The whole stitched image as PNG, ready for `CaptureEngine.ingest` (which turns an
    /// over-25 MB PNG into JPEG).
    public func pngData() -> Data? {
        image().flatMap { ImageNormalizer.encode($0, as: .png) }
    }

    /// The bottom `rows` rows, for the live preview.
    public func tail(rows: Int) -> CGImage? {
        let n = min(rows, height)
        // Only the last rows are copied: the whole image can be 200 MB.
        let fromBody = max(0, n * rowBytes - footer.count)
        let bytes = Array(body.suffix(fromBody)) + footer.suffix(n * rowBytes)
        return Self.makeImage(Data(bytes), width: width, height: n)
    }

    /// BGRA with the alpha byte ignored (screen frames are opaque), so the PNG has no alpha channel.
    static let bgra = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)

    private static func makeImage(_ data: Data, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bgra, provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
