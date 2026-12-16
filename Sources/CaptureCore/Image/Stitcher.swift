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
    /// The image grew by this many rows (new content below, or above when scrolling up).
    case appended(Int)
    /// Nothing moved (or something changed in place, like a blinking caret).
    case unchanged
    /// The content moved, but only over what's already captured.
    case alreadyCaptured
    /// The frame doesn't overlap the last one: scrolled further than the area between frames.
    case lost
    /// The image is as tall as an upload may be; nothing more is added.
    case reachedLimit
}

/// Stitches frames of a scrolling area into one tall image, growing it down or up.
///
/// Each frame is matched to the last accepted one by row hashes: rows that moved vote for how far
/// they moved, and the winning offset must then line up across the whole overlap.
///
/// Each move also measures the frame's chrome: the top and bottom rows that aren't shown to move
/// with the content (a sticky header, a composer, solid padding, a translucent bar). It errs tall:
/// a row is content only on evidence (it has detail, it changed, and it matches at the offset).
/// The output is `header + body + footer`. The body is content only. The header is the highest
/// frame's rows above where the body starts, and the footer the lowest frame's rows below where
/// it ends, so each always sits right against the body and the image spans the highest and
/// lowest points reached. Content mistaken for chrome is then kept through those frames' own
/// pixels: never duplicated, never lost.
/// `shift` places the last frame over the body: frame row r is body row r + shift.
public final class Stitcher {
    static let maxSide = 20_000
    static let maxPixels = 50_000_000
    /// A row seen more often than this in the last frame is too common to say where content moved.
    static let maxRepeats = 3
    static let minVotes = 4
    static let minAgreement = 0.5
    /// Of the rows with something in them, this share must line up at the chosen offset.
    static let minOverlapAgreement = 0.8
    /// Up to this share of the rows with something in them may change without any movement
    /// before the frame counts as lost.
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
    /// Which end the gap is at: the top when the last move was upward.
    public private(set) var gapAtTop = false

    private let rowBytes: Int
    /// The first frame, held as it is until the first move shows what's chrome and what's content.
    private var first: StitchFrame?
    /// The last move's chrome, which limits which rows vote on the next one.
    private var lastChrome: (header: Int, footer: Int)?
    private var headerPixels: [UInt8] = []
    private var footerPixels: [UInt8] = []
    /// Content added above the start, as blocks in the order they were added (nearest first).
    private var above: [[UInt8]] = []
    private var aboveRows = 0
    /// Content from the start down.
    private var below: [UInt8] = []
    private var shift = 0
    /// Where (in body rows) the frames that gave the header and footer had their top and bottom.
    private var headerEdge = 0
    private var footerEdge = 0
    private var last: StitchFrame?
    private var lastHashes: [UInt64] = []
    private var lastUniform: [Bool] = []
    private var movedUp = false
    private var preview = PreviewStrip()

    public init(width: Int, height: Int) {
        self.width = width
        frameHeight = height
        rowBytes = width * 4
        maxHeight = Self.maxHeight(forWidth: width)
    }

    private var bodyRows: Int { aboveRows + below.count / max(rowBytes, 1) }

    public var height: Int {
        if first != nil { return frameHeight }
        return (headerPixels.count + footerPixels.count) / max(rowBytes, 1) + bodyRows
    }

    /// The stitched rows (tests compare them; the app uses `pngData`).
    var pixels: [UInt8] {
        if let first { return first.pixels }
        return headerPixels + above.reversed().flatMap { $0 } + below + footerPixels
    }

    @discardableResult
    public func add(_ frame: StitchFrame) -> StitchOutcome {
        precondition(frame.width == width && frame.height == frameHeight, "every frame is the area's size")
        if reachedLimit { return .reachedLimit }
        let hashes = rowHashes(frame)
        let uniform = (0..<frameHeight).map { isUniform(frame, row: $0) }
        guard last != nil else {
            first = frame
            accept(frame, hashes: hashes, uniform: uniform)
            if frameHeight >= maxHeight { reachedLimit = true }
            return .started
        }
        let h = frameHeight
        let isStatic = (0..<h).map { hashes[$0] == lastHashes[$0] }
        if !isStatic.contains(false) { return .unchanged }

        guard let (d, found) = placement(hashes, uniform: uniform, isStatic: isStatic) else {
            // Count only rows with something in them (in either frame): on a mostly blank page,
            // blank rows match anywhere and would hide that the content has gone.
            var informative = 0, changed = 0
            for i in 0..<h where !uniform[i] || !lastUniform[i] {
                informative += 1
                if !isStatic[i] { changed += 1 }
            }
            if Double(changed) <= Self.inPlaceShare * Double(max(informative, 1)) { return .unchanged }
            return gap()
        }

        let chrome = found
        if let pending = first {
            // The first move: the first frame's content becomes the body.
            first = nil
            headerPixels = rows(pending, 0 ..< found.header)
            footerPixels = rows(pending, (h - found.footer) ..< h)
            below = rows(pending, found.header ..< (h - found.footer))
            shift = -found.header
            headerEdge = shift
            footerEdge = h + shift
            preview.reset(width: width, maxWidth: previewWidth)
            preview.addBelow(below, rowBytes: rowBytes)
        }

        let s = shift + d
        let top = chrome.header + s, bottom = h - chrome.footer + s
        let room = maxHeight - height
        let heightBefore = height
        var limited = false
        if bottom > bodyRows {
            let start = bodyRows - s
            guard start >= chrome.header else { return gap() }
            let take = min(bottom - bodyRows, room)
            limited = take < bottom - bodyRows
            let added = rows(frame, start ..< (start + take))
            below += added
            preview.addBelow(added, rowBytes: rowBytes)
        }
        var newShift = s
        if top < 0 {
            let end = -s
            guard end <= h - chrome.footer else { return gap() }
            let take = min(end - chrome.header, room)
            limited = limited || take < end - chrome.header
            let added = rows(frame, (end - take) ..< end)
            above.append(added)
            aboveRows += take
            newShift += take
            headerEdge += take
            footerEdge += take
            preview.addAbove(added, rowBytes: rowBytes)
        }
        shift = newShift
        // The highest and lowest frames give the ends, cut to meet the body exactly.
        if shift < headerEdge {
            headerEdge = shift
            headerPixels = rows(frame, 0 ..< -shift)
        }
        if h + shift > footerEdge {
            footerEdge = h + shift
            footerPixels = rows(frame, (bodyRows - shift) ..< h)
        }
        if height > maxHeight {
            footerPixels.removeLast(min((height - maxHeight) * rowBytes, footerPixels.count))
            limited = true
        }
        lastChrome = chrome
        hasGap = false
        movedUp = d < 0
        accept(frame, hashes: hashes, uniform: uniform)
        if limited || height >= maxHeight {
            reachedLimit = true
            return .reachedLimit
        }
        let grew = height - heightBefore
        return grew > 0 ? .appended(grew) : .alreadyCaptured
    }

    private func gap() -> StitchOutcome {
        hasGap = true
        gapAtTop = movedUp
        return .lost
    }

    private func rows(_ frame: StitchFrame, _ range: Range<Int>) -> [UInt8] {
        Array(frame.pixels[(range.lowerBound * rowBytes) ..< (range.upperBound * rowBytes)])
    }

    private func accept(_ frame: StitchFrame, hashes: [UInt64], uniform: [Bool]) {
        last = frame
        lastHashes = hashes
        lastUniform = uniform
    }

    /// How far the content moved up (negative: down) and the chrome, or nil when the frame can't be
    /// placed. Rows that moved vote for an offset; the winner must then agree with the last frame
    /// across the whole overlap, so one repeated element can't place it.
    private func placement(_ hashes: [UInt64], uniform: [Bool], isStatic: [Bool]) -> (Int, (header: Int, footer: Int))? {
        let h = frameHeight
        var positions: [UInt64: [Int]] = [:]
        for (j, hash) in lastHashes.enumerated() { positions[hash, default: []].append(j) }
        // Once the chrome is known, only content counts: a row that lands in the header or the
        // footer can never match, and counting it would drown a long move's real votes.
        let content = lastChrome.map { $0.header ..< (h - $0.footer) } ?? 0 ..< h
        var eligible: [Int] = []
        var votes: [Int: Int] = [:]
        for i in content where !isStatic[i] && !uniform[i] {
            guard let found = positions[hashes[i]] else {
                eligible.append(i)
                continue
            }
            guard found.count <= Self.maxRepeats else { continue }
            eligible.append(i)
            for j in found where j != i && content.contains(j) { votes[j - i, default: 0] += 1 }
        }
        let ranked = votes.sorted { $0.value != $1.value ? $0.value > $1.value : abs($0.key) < abs($1.key) }
        for (d, count) in ranked {
            guard count >= Self.minVotes else { return nil }
            let candidates = eligible.lazy.filter { content.contains($0 + d) }.count
            guard Double(count) >= Self.minAgreement * Double(max(candidates, 1)) else { continue }
            let found = measureChrome(d, hashes, uniform: uniform)
            guard found.header + found.footer + abs(d) < h else { continue }
            // Checked over everything shown to be out of step, not the generous chrome, so a
            // repeated element can't slip through on a few rows.
            if overlapAgrees(d, strictChrome(d, hashes), hashes, uniform: uniform, isStatic: isStatic) { return (d, found) }
        }
        return nil
    }

    /// The rows at the top and bottom not shown to move with the content. Screen row y is content
    /// only on evidence: it has detail, it changed, and it matches the other frame at offset `d`.
    /// Solid rows and rows that didn't change are no evidence, so padding the colour of the page
    /// counts as chrome: erring tall is safe (see the type's notes), erring short is not.
    private func measureChrome(_ d: Int, _ hashes: [UInt64], uniform: [Bool]) -> (header: Int, footer: Int) {
        let h = frameHeight
        func isContent(_ y: Int) -> Bool {
            guard hashes[y] != lastHashes[y] else { return false }
            // This frame's row y shows up at y + d in the last one, or the last one's row y at y - d here.
            if (0..<h).contains(y + d), !uniform[y], hashes[y] == lastHashes[y + d] { return true }
            if (0..<h).contains(y - d), !lastUniform[y], lastHashes[y] == hashes[y - d] { return true }
            return false
        }
        var header = 0
        while header < h, !isContent(header) { header += 1 }
        var footer = 0
        while footer < h - header, !isContent(h - 1 - footer) { footer += 1 }
        return (header, footer)
    }

    /// Only the rows at each end shown to be out of step with the content: pairs that should match at
    /// offset `d` but don't, counted in from each end. A tight bound, for checking a placement.
    private func strictChrome(_ d: Int, _ hashes: [UInt64]) -> (header: Int, footer: Int) {
        let h = frameHeight
        var header = 0
        var i = max(0, -d)
        while i < h, i + d < h, hashes[i] != lastHashes[i + d] { header += 1; i += 1 }
        var footer = 0
        i = min(h, h - d) - 1
        while i >= 0, i + d >= 0, hashes[i] != lastHashes[i + d] { footer += 1; i -= 1 }
        return (header, footer)
    }

    /// Whether the frame, shifted by `d`, matches the last one wherever either has something in
    /// it, inside the content (between the chrome) and leaving out rows that didn't move.
    private func overlapAgrees(_ d: Int, _ chrome: (header: Int, footer: Int), _ hashes: [UInt64],
                               uniform: [Bool], isStatic: [Bool]) -> Bool {
        let h = frameHeight
        let content = chrome.header ..< (h - chrome.footer)
        var agree = 0, disagree = 0
        for i in content where content.contains(i + d) && !isStatic[i] && (!uniform[i] || !lastUniform[i + d]) {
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

    /// The whole stitched image. Frames from ScreenCaptureKit are BGRA.
    func image() -> CGImage? {
        // One copy into Data: the image can be 200 MB.
        var data = Data(capacity: height * rowBytes)
        if let first {
            data.append(contentsOf: first.pixels)
        } else {
            data.append(contentsOf: headerPixels)
            for block in above.reversed() { data.append(contentsOf: block) }
            data.append(contentsOf: below)
            data.append(contentsOf: footerPixels)
        }
        return Self.makeImage(data, width: width, height: height)
    }

    /// The whole stitched image as PNG, ready for `CaptureEngine.ingest` (which turns an
    /// over-25 MB PNG into JPEG).
    public func pngData() -> Data? {
        image().flatMap { ImageNormalizer.encode($0, as: .png) }
    }

    private var previewWidth = 240

    /// The whole image so far, shrunk by a whole factor to at most `maxWidth` pixels wide. Kept up
    /// to date as rows are added, so it costs little however tall the image is.
    public func preview(maxWidth: Int) -> CGImage? {
        if maxWidth != previewWidth {
            previewWidth = maxWidth
            if first == nil { rebuildPreview() }
        }
        let shrink = PreviewStrip.factor(width: width, maxWidth: maxWidth)
        let outWidth = width / shrink
        if let first {
            let small = PreviewStrip.shrink(first.pixels, width: width, rows: frameHeight, by: shrink)
            return Self.makeImage(Data(small), width: outWidth, height: small.count / (outWidth * 4))
        }
        let top = PreviewStrip.shrink(headerPixels, width: width, rows: headerPixels.count / rowBytes, by: shrink)
        let bottom = PreviewStrip.shrink(footerPixels, width: width, rows: footerPixels.count / rowBytes, by: shrink)
        let all = top + preview.pixels + bottom
        return Self.makeImage(Data(all), width: outWidth, height: all.count / max(outWidth * 4, 1))
    }

    private func rebuildPreview() {
        preview.reset(width: width, maxWidth: previewWidth)
        for block in above.reversed() { preview.addBelow(block, rowBytes: rowBytes) }
        preview.addBelow(below, rowBytes: rowBytes)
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

/// The body shrunk by a whole factor, kept in step as rows are added above or below. Rows wait
/// at each end until there are enough to make a whole shrunk row.
struct PreviewStrip {
    private var factor = 1
    private var width = 0
    private var aboveBlocks: [[UInt8]] = []
    private var belowPixels: [UInt8] = []
    private var pendingAbove: [UInt8] = []
    private var pendingBelow: [UInt8] = []

    static func factor(width: Int, maxWidth: Int) -> Int {
        max(1, (width + maxWidth - 1) / max(maxWidth, 1))
    }

    var pixels: [UInt8] { aboveBlocks.reversed().flatMap { $0 } + belowPixels }

    mutating func reset(width: Int, maxWidth: Int) {
        self = PreviewStrip()
        self.width = width
        factor = Self.factor(width: width, maxWidth: maxWidth)
    }

    mutating func addBelow(_ rows: [UInt8], rowBytes: Int) {
        pendingBelow += rows
        let whole = (pendingBelow.count / rowBytes) / factor * factor
        guard whole > 0 else { return }
        belowPixels += Self.shrink(Array(pendingBelow.prefix(whole * rowBytes)), width: width, rows: whole, by: factor)
        pendingBelow.removeFirst(whole * rowBytes)
    }

    mutating func addAbove(_ rows: [UInt8], rowBytes: Int) {
        pendingAbove = rows + pendingAbove
        let count = pendingAbove.count / rowBytes
        let whole = count / factor * factor
        guard whole > 0 else { return }
        // The rows nearest what's already shrunk are the bottom ones.
        aboveBlocks.append(Self.shrink(Array(pendingAbove.suffix(whole * rowBytes)), width: width, rows: whole, by: factor))
        pendingAbove.removeLast(whole * rowBytes)
    }

    /// Averages each `by` × `by` block of BGRA pixels; leftover rows and columns are dropped.
    static func shrink(_ pixels: [UInt8], width: Int, rows: Int, by k: Int) -> [UInt8] {
        let outW = width / k, outH = rows / k
        guard outW > 0, outH > 0 else { return [] }
        if k == 1 { return Array(pixels.prefix(outH * width * 4)) }
        var out = [UInt8](repeating: 0, count: outW * outH * 4)
        let area = k * k
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<outH {
                    for x in 0..<outW {
                        var b = 0, g = 0, r = 0
                        for dy in 0..<k {
                            var p = ((y * k + dy) * width + x * k) * 4
                            for _ in 0..<k {
                                b += Int(src[p]); g += Int(src[p + 1]); r += Int(src[p + 2])
                                p += 4
                            }
                        }
                        let o = (y * outW + x) * 4
                        dst[o] = UInt8(b / area); dst[o + 1] = UInt8(g / area); dst[o + 2] = UInt8(r / area); dst[o + 3] = 255
                    }
                }
            }
        }
        return out
    }
}
