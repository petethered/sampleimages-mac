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

extension StitchFrame {
    /// The frame as PNG, for the diagnostics switch (BGRA, as ScreenCaptureKit gives it).
    public func pngData() -> Data? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: Stitcher.bgra, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return ImageNormalizer.encode(image, as: .png)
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
    /// The frame is held back (half drawn, or not placed yet): the next frame, or `settle`, decides.
    case held
    /// The content moved, but only over what's already captured.
    case alreadyCaptured
    /// The frame doesn't overlap the last one: scrolled further than the area between frames. Said
    /// once it's sure: after `maxHeldInARow` held frames, or at `settle`.
    case lost
    /// The image is as tall as an upload may be; nothing more is added.
    case reachedLimit
}

/// Stitches frames of a scrolling area into one tall image, growing it down or up.
///
/// Each frame is placed against the last accepted one (the reference). The frame is cut into
/// vertical bands, and each band finds its own offset by correlating its edge profile (how much
/// detail each row has) with the reference's, over the rows that changed. Bands that agree outvote
/// ones that don't: something that stays put while the rest scrolls (a floating bubble), or that
/// changes in place (a hover, shading). A consensus of no movement is an in-place change and
/// becomes the new reference. When the bands' offset doesn't check out, exact row hashes vote. Either
/// way the offset must then line up, row by row, across the whole overlap, in the columns that
/// agree with it, so a repeated element can't place a frame. Rows match if their colours are
/// near enough, or failing that their shapes (Messages shades its bubbles by screen position).
///
/// Apps redraw a scrolling view in pieces, so a frame can be half drawn: part of it still showing
/// the reference, or some columns a frame behind the rest. Such a frame is held back rather than
/// made the reference, and the next frame usually replaces it. A held frame is used after all
/// when the next frame can't be placed without it, when it reached further than the next (the
/// scrolling turned back), or when frames stop (`settle`). A frame that can't be placed is held
/// too: it's a gap only once that's confirmed, by `maxHeldInARow` such frames or by frames stopping.
///
/// Each move also measures the frame's chrome: the top and bottom rows that aren't shown to move
/// with the content (a sticky header, a composer, solid padding, a translucent bar). It errs tall:
/// a row is content only on evidence (it has detail, it changed, and it matches at the offset).
/// The output is `header + body + footer`. The body is content only. The header is the highest
/// frame's rows above where the body starts, and the footer the lowest frame's rows below where
/// it ends, so each always sits right against the body and the image spans the highest and
/// lowest points reached. Content mistaken for chrome is then kept through those frames' own
/// pixels: never duplicated, never lost.
/// `shift` places the reference over the body: frame row r is body row r + shift.
public final class Stitcher {
    static let maxSide = 20_000
    static let maxPixels = 50_000_000
    /// A row seen more often than this in the last frame is too common to say where content moved.
    static let maxRepeats = 3
    /// Row-hash voting: an offset needs this many votes, from at least this share of the rows
    /// that could have voted for it.
    static let minVotes = 4
    static let minAgreement = 0.5
    /// Of the rows with something in them, this share must line up at the chosen offset (and,
    /// band by band, for a band to count at it).
    static let minOverlapAgreement = 0.8
    /// Up to this share of the band rows with something in them may change without any movement
    /// before the frame counts as lost (when nothing places it).
    static let inPlaceShare = 0.25
    /// Two rows are the same if the colour bytes that differ by more than `nearDifference` are at
    /// most 1 in this many of their ink (bytes that stand out from the row's first pixel, or the
    /// band's when comparing some bands only): rendering
    /// noise passes, but two different sparse rows (the tips of letters) don't.
    static let nearShare = 20
    static let nearDifference = 32
    /// …and if their colour bytes differ by at most this on average, so a flat colour change
    /// (white page against a light grey bar) never passes as noise.
    static let nearMean = 3
    /// Rows match by shape if their grey steps differ by more than `stepDifference` in at most 1 in
    /// `stepShare` of the places either has detail (a step that big), and by `nearMean` on average.
    static let stepDifference = 16
    static let stepShare = 4
    /// A frame that moved is half drawn if more than this share of its detailed content rows didn't.
    static let staleShare = 0.2
    /// At most this many frames in a row are held back; then the next is used as it is, or is a gap.
    static let maxHeldInARow = 3
    /// A row is one colour if every colour byte is within this of its first pixel's.
    static let flatTolerance = 8
    /// At most this many bands, each at least `minBandWidth` pixels wide.
    static let maxBands = 16
    static let minBandWidth = 16
    /// Grey steps between neighbouring pixels up to this are noise, not detail.
    static let edgeFloor = 8
    /// A band with more than 1 in this many of its rows staying put while the frame moves is left out.
    static let stillShare = 10
    /// Band votes this close count as one offset.
    static let voteTolerance = 2
    /// A band's offset must leave at least 1 in this many rows overlapping.
    static let minOverlapFraction = 5
    /// A band's best offset counts as a vote only if its edge profiles correlate at least this well.
    static let minCorrelation = 0.8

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
    /// Column ranges of the bands, and a mask for all of them and for each one.
    private let bandColumns: [Range<Int>]
    private let fullMask: BandMask
    private let singleMasks: [BandMask]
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
    /// The reference (last accepted frame) and the frame being placed, with what's known of each.
    private var last: StitchFrame?
    private var lastF: FrameFeatures?
    private var current: StitchFrame?
    private var currentF: FrameFeatures?
    /// For the frame being placed: whether each row is unchanged from the reference, whole and per
    /// band. Like `current`, only meaningful while `place` runs.
    private var rowUnchanged: [Bool] = []
    private var bandUnchanged: [Bool] = []
    private var movedUp = false
    /// Frames in a row held back (half drawn or not placed), and the latest of them.
    private var heldInARow = 0
    private var held: StitchFrame?
    /// How far the held frame moved from the reference, if it could be placed.
    private var heldMove: Int?
    /// How many frames have become the reference.
    private var accepted = 0
    private var preview = PreviewStrip()
    private var previewWidth = 240

    public convenience init(width: Int, height: Int) {
        self.init(width: width, height: height, maxHeight: Self.maxHeight(forWidth: width))
    }

    /// `maxHeight` other than the upload limit is for tests.
    init(width: Int, height: Int, maxHeight: Int) {
        self.width = width
        frameHeight = height
        rowBytes = width * 4
        self.maxHeight = maxHeight
        let count = max(1, min(Self.maxBands, width / Self.minBandWidth))
        let columns = (0..<count).map { (width * $0 / count) ..< (width * ($0 + 1) / count) }
        bandColumns = columns
        fullMask = BandMask(Array(repeating: true, count: count), columns: columns)
        singleMasks = (0..<count).map { b in BandMask((0..<count).map { $0 == b }, columns: columns) }
    }

    private var bands: Int { bandColumns.count }
    private var bodyRows: Int { aboveRows + below.count / max(rowBytes, 1) }

    /// Where the reference's top is on the page, in rows from where the capture started (for
    /// checking placements against real frames: `STITCH_TRACE`).
    var position: Int { shift - aboveRows }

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
        let earlier = held.map { (frame: $0, move: heldMove) }
        held = nil
        heldMove = nil
        return handle(frame, earlier: earlier)
    }

    /// Places a frame, given the frame held back before it (if any) and how far that had moved.
    private func handle(_ frame: StitchFrame, earlier: (frame: StitchFrame, move: Int?)?) -> StitchOutcome {
        let canHold = !hasGap && heldInARow < Self.maxHeldInARow
        switch place(frame, mayHold: canHold) {
        case let .done(outcome, move):
            heldInARow = 0
            // The held frame may have reached further than this one (the scrolling turned back):
            // keep its far end.
            if let earlier, let earlierMove = earlier.move, let move, Self.reachesFurther(earlierMove, than: move) {
                keepFarEnd(of: earlier.frame)
            }
            return outcome
        case let .wantsHold(move):
            if let earlier, let earlierMove = earlier.move, Self.reachesFurther(earlierMove, than: move),
               take(earlier.frame) {
                return handle(frame, earlier: nil)
            }
            hold(frame, move: move)
            return .held
        case .unplaced:
            // The held frame may be the step between them: take it as it is, then try again.
            if let earlier, take(earlier.frame) { return handle(frame, earlier: nil) }
            // It may be half drawn (the next frame will place), or past the overlap: hold it until
            // that's clear.
            if canHold {
                hold(frame, move: nil)
                return .held
            }
            return gap()
        }
    }

    /// Whether a frame `held` rows from the reference reaches past one `move` rows from it (and
    /// past the reference itself), up or down.
    private static func reachesFurther(_ held: Int, than move: Int) -> Bool {
        held > max(0, move) || held < min(0, move)
    }

    private func hold(_ frame: StitchFrame, move: Int?) {
        held = frame
        heldMove = move
        heldInARow += 1
    }

    /// Call when frames stop coming (the scrolling stopped, or the capture is done): a frame held
    /// back is taken as it is, placed or lost. Nil when nothing was held.
    @discardableResult
    public func settle() -> StitchOutcome? {
        guard let frame = held else { return nil }
        held = nil
        heldMove = nil
        if case .done(let outcome, _) = place(frame, mayHold: false) { return outcome }
        return gap()
    }

    /// What placing a frame came to: done (with what it did and how far it moved from the
    /// reference, if it's placed), placed but better held back, or not placed.
    private enum Placing {
        case done(StitchOutcome, move: Int?)
        case wantsHold(move: Int)
        case unplaced
    }

    /// Takes a held frame as it is. True if it became the reference.
    private func take(_ frame: StitchFrame) -> Bool {
        let before = accepted
        _ = place(frame, mayHold: false)
        return accepted != before
    }

    /// Adds what a frame held back shows beyond the image, keeping the reference as it is. Only rows
    /// it shows to be content: it may be half drawn, so its chrome (perhaps stale rows) isn't used.
    private func keepFarEnd(of frame: StitchFrame) {
        let saved = (last: last, lastF: lastF, chrome: lastChrome, shift: shift, movedUp: movedUp)
        let placed = place(frame, mayHold: false, contentOnly: true)
        last = saved.last
        lastF = saved.lastF
        lastChrome = saved.chrome
        movedUp = saved.movedUp
        // The reference is `move` rows above the held frame, wherever that was placed (this also
        // covers rows added above, and a first move, which sets where the body starts).
        if case .done(_, let move?) = placed { shift -= move } else { shift = saved.shift }
    }

    /// Places a frame against the reference and, unless it's better held back (`mayHold`), takes
    /// it: the image grows and it becomes the reference. `contentOnly` leaves the header and footer
    /// as they are.
    private func place(_ frame: StitchFrame, mayHold: Bool, contentOnly: Bool = false) -> Placing {
        // Past the cap, nothing more is added (a held frame may still come this way).
        if reachedLimit { return .done(.reachedLimit, move: nil) }
        let features = FrameFeatures(frame, bands: bandColumns)
        guard last != nil else {
            first = frame
            accept(frame, features)
            if frameHeight >= maxHeight { reachedLimit = true }
            return .done(.started, move: nil)
        }
        current = frame
        currentF = features
        defer { current = nil; currentF = nil }
        let h = frameHeight
        // Which rows (and band rows) didn't change: rows are independent, so over the cores.
        var unchanged = [Bool](repeating: false, count: h), unchangedBands = [Bool](repeating: false, count: h * bands)
        // (The workers only read the frames and their features, and write their own rows.)
        unchanged.withUnsafeMutableBufferPointer { rowFlags in
            unchangedBands.withUnsafeMutableBufferPointer { cells in
                inChunks(of: h) { chunk in
                    for y in chunk {
                        rowFlags[y] = same(y, y, fullMask)
                        for b in 0..<bands { cells[y * bands + b] = rowFlags[y] || same(y, y, singleMasks[b]) }
                    }
                }
            }
        }
        rowUnchanged = unchanged
        bandUnchanged = unchangedBands
        if !rowUnchanged.contains(false) { return .done(.unchanged, move: 0) }

        let content = lastChrome.map { $0.header ..< (h - $0.footer) } ?? 0 ..< h
        // The bands look at the whole frame: they skip rows that didn't change, and the chrome errs
        // tall (a blank end of the page reads as footer), so the content range can be far too short.
        let consensus = bandConsensus(0 ..< h)
        if consensus == 0 {
            // The bands agree nothing moved: something changed in place. It's the new reference
            // (and, before the first move, what the image shows).
            if first != nil { first = frame }
            accept(frame, features)
            return .done(.unchanged, move: 0)
        }
        guard let (d, chrome, mask) = placement(consensus, content) else {
            // Nothing placed it: a small change (in rows and columns) happened in place, a big one
            // is a gap. Count only band rows with something in them (in either frame): on a mostly
            // blank page, blank rows match anywhere and would hide that the content has gone.
            var informative = 0, changed = 0
            for k in 0..<(h * bands) where !features.bandUniform[k] || !lastF!.bandUniform[k] {
                informative += 1
                if !bandUnchanged[k] { changed += 1 }
            }
            if Double(changed) <= Self.inPlaceShare * Double(max(informative, 1)) { return .done(.unchanged, move: nil) }
            return .unplaced
        }

        // A frame half drawn, or with columns left out of the match (drawn a frame behind the rest,
        // or something that stays put), would poison the reference: wait for a whole one.
        if mayHold, mask.leavesOutContent || halfDrawn(d, mask, content) { return .wantsHold(move: d) }

        // New rows may come from what was taken for chrome only if it's blank: blank rows that
        // didn't change can't be shown to move, but they're the same whichever they are. Checked
        // before anything changes, so a frame that fails it can be tried again later.
        let bodyNow = first == nil ? bodyRows : h - chrome.header - chrome.footer
        let sNow = (first == nil ? shift : -chrome.header) + d
        // And the frame must reach the image: rows between them would come from outside it.
        if h - chrome.footer + sNow > bodyNow {
            let start = bodyNow - sNow
            guard start >= 0, start >= chrome.header || (start ..< chrome.header).allSatisfy({ features.uniform[$0] })
            else { return .unplaced }
        }
        if chrome.header + sNow < 0 {
            let end = -sNow
            guard end <= h, end <= h - chrome.footer || ((h - chrome.footer) ..< end).allSatisfy({ features.uniform[$0] })
            else { return .unplaced }
        }

        if let pending = first {
            // The first move: the first frame's content becomes the body.
            first = nil
            headerPixels = rows(pending, 0 ..< chrome.header)
            footerPixels = rows(pending, (h - chrome.footer) ..< h)
            below = rows(pending, chrome.header ..< (h - chrome.footer))
            shift = -chrome.header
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
            let taken = min(bottom - bodyRows, room)
            limited = taken < bottom - bodyRows
            let added = rows(frame, start ..< (start + taken))
            below += added
            // Rows now shown to be content leave the footer (the lowest frame's rows below the body).
            footerPixels.removeFirst(min(taken * rowBytes, footerPixels.count))
            // The footer always starts where the body ends (it may now be empty).
            footerEdge = max(footerEdge, bodyRows)
            preview.addBelow(added, rowBytes: rowBytes)
        }
        var newShift = s
        if top < 0 {
            let end = -s
            let taken = min(end - chrome.header, room)
            limited = limited || taken < end - chrome.header
            let added = rows(frame, (end - taken) ..< end)
            above.append(added)
            aboveRows += taken
            newShift += taken
            // …and the header, likewise.
            let fromHeader = min(taken, headerPixels.count / rowBytes)
            headerPixels.removeLast(fromHeader * rowBytes)
            headerEdge = min(headerEdge + taken, 0)
            footerEdge += taken
            preview.addAbove(added, rowBytes: rowBytes)
        }
        shift = newShift
        // The highest and lowest frames give the ends, cut to meet the body exactly.
        if !contentOnly, shift < headerEdge {
            headerEdge = shift
            headerPixels = rows(frame, 0 ..< -shift)
        }
        if !contentOnly, h + shift > footerEdge {
            footerEdge = h + shift
            footerPixels = rows(frame, (bodyRows - shift) ..< h)
        }
        if height > maxHeight {
            // Over the cap: the end that grew loses what doesn't fit.
            let over = height - maxHeight
            if movedUp || d < 0 {
                let cut = min(over, headerPixels.count / rowBytes)
                headerPixels.removeFirst(cut * rowBytes)
                headerEdge += cut
            }
            footerPixels.removeLast(min((height - maxHeight) * rowBytes, footerPixels.count))
            limited = true
        }
        lastChrome = chrome
        hasGap = false
        movedUp = d < 0
        accept(frame, features)
        if limited || height >= maxHeight {
            reachedLimit = true
            return .done(.reachedLimit, move: d)
        }
        let grew = height - heightBefore
        return .done(grew > 0 ? .appended(grew) : .alreadyCaptured, move: d)
    }

    private func gap() -> StitchOutcome {
        hasGap = true
        gapAtTop = movedUp
        return .lost
    }

    private func rows(_ frame: StitchFrame, _ range: Range<Int>) -> [UInt8] {
        Array(frame.pixels[(range.lowerBound * rowBytes) ..< (range.upperBound * rowBytes)])
    }

    private func accept(_ frame: StitchFrame, _ features: FrameFeatures) {
        last = frame
        lastF = features
        accepted += 1
        heldInARow = 0
    }

    /// Whether the frame's row i shows the same thing as the reference's row j, in the mask's
    /// columns: identical, or near enough (see `nearShare`).
    private func same(_ i: Int, _ j: Int, _ mask: BandMask) -> Bool {
        let a = currentF!, b = lastF!
        let inkA: Int, inkB: Int, columns: Int
        if mask.isFull {
            if a.hashes[i] == b.hashes[j] { return true }
            inkA = a.ink[i]; inkB = b.ink[j]; columns = width
        } else {
            inkA = mask.bands.indices.reduce(0) { mask.bands[$1] ? $0 + a.bandInk[i * bands + $1] : $0 }
            inkB = mask.bands.indices.reduce(0) { mask.bands[$1] ? $0 + b.bandInk[j * bands + $1] : $0 }
            columns = mask.columnCount
        }
        let allowed = max(inkA, inkB) / Self.nearShare
        let budget = Self.nearMean * columns * 3
        let colours = current!.pixels.withUnsafeBufferPointer { pa in
            last!.pixels.withUnsafeBufferPointer { pb in
                let ai = i * rowBytes, bj = j * rowBytes
                var far = 0, total = 0
                for range in mask.ranges {
                    var k = range.lowerBound * 4
                    while k < range.upperBound * 4 {
                        for c in 0..<3 {
                            let diff = abs(Int(pa[ai + k + c]) - Int(pb[bj + k + c]))
                            total += diff
                            if diff > Self.nearDifference {
                                far += 1
                                if far > allowed { return false }
                            }
                        }
                        if total > budget { return false }
                        k += 4
                    }
                }
                return true
            }
        }
        return colours || sameShape(i, j, mask)
    }

    /// Whether the rows have the same detail, judged by the grey steps between neighbouring pixels:
    /// content whose colour depends on where it is on screen (Messages shades its bubbles by
    /// position) keeps its shape as it scrolls. A row with no detail never matches this way.
    private func sameShape(_ i: Int, _ j: Int, _ mask: BandMask) -> Bool {
        let ga = currentF!.grey, gb = lastF!.grey
        let ai = i * width, bj = j * width
        var total = 0, far = 0, detail = 0
        for range in mask.ranges {
            for x in max(range.lowerBound, 1) ..< range.upperBound {
                let sa = Int(ga[ai + x]) - Int(ga[ai + x - 1]), sb = Int(gb[bj + x]) - Int(gb[bj + x - 1])
                let diff = abs(sa - sb)
                total += diff
                if diff > Self.stepDifference { far += 1 }
                if abs(sa) > Self.stepDifference || abs(sb) > Self.stepDifference { detail += 1 }
            }
        }
        return detail > 0 && total <= Self.nearMean * mask.columnCount && far * Self.stepShare <= detail
    }

    /// Whether the row didn't change from the reference, in the mask's columns.
    private func isUnchanged(_ y: Int, _ mask: BandMask) -> Bool {
        if mask.isFull || rowUnchanged[y] { return rowUnchanged[y] }
        for b in 0..<bands where mask.bands[b] && !bandUnchanged[y * bands + b] { return false }
        return true
    }

    /// Whether the row is one colour in the mask's columns, in this frame or the reference.
    private func isUniform(_ y: Int, _ mask: BandMask, inLast: Bool) -> Bool {
        let f = inLast ? lastF! : currentF!
        if mask.isFull { return f.uniform[y] }
        for b in 0..<bands where mask.bands[b] && !f.bandUniform[y * bands + b] { return false }
        return true
    }

    /// The offset most bands agree on, or nil. Each band correlates its edge profile with the
    /// reference's where rows changed; a good enough best offset is a vote, and a
    /// majority of the votes wins (0: the change was in place).
    private func bandConsensus(_ content: Range<Int>) -> Int? {
        var votes: [Int: Int] = [:]
        var voters = 0
        for b in 0..<bands {
            guard let (d, score) = bandOffset(b, content), score >= Self.minCorrelation else { continue }
            votes[d, default: 0] += 1
            voters += 1
        }
        // Votes a row or two apart count together: apps draw columns a frame apart, so some bands
        // can trail the rest by a little. The offset with the most exact votes in the winning
        // cluster is the one tried first (the placement also tries either side).
        func support(_ d: Int) -> Int { votes.reduce(0) { abs($1.key - d) <= Self.voteTolerance ? $0 + $1.value : $0 } }
        guard let best = votes.max(by: { a, b in
            let sa = support(a.key), sb = support(b.key)
            if sa != sb { return sa < sb }
            if a.value != b.value { return a.value < b.value }
            return abs(a.key) > abs(b.key)
        }), support(best.key) * 2 > voters else { return nil }
        return best.key
    }

    /// The band's best offset and its correlation: coarse (4-row sums) over every offset, then
    /// row by row around the three best coarse peaks.
    private func bandOffset(_ b: Int, _ content: Range<Int>) -> (Int, Double)? {
        let a = currentF!.signal[b], r = lastF!.signal[b]
        let n = content.count
        let changed = content.map { !bandUnchanged[$0 * bands + b] }
        let blank = content.map { bandUnchanged[$0 * bands + b] && currentF!.bandUniform[$0 * bands + b] }
        let minPairs = max(16, n / 10)
        // An offset must leave a fifth of the rows overlapping: past that, a few chance pairs
        // correlate as well as the real thing.
        let minOverlap = n / Self.minOverlapFraction
        guard changed.contains(true) else { return nil }
        let x = content.map { a[$0] }, y = content.map { r[$0] }
        let k = n >= 256 ? 4 : 1
        var candidates: [Int]
        if k == 1 {
            candidates = Array((1 - n) ..< n)
        } else {
            let m = n / k
            var cx = [Double](repeating: 0, count: m), cy = cx
            var cChanged = [Bool](repeating: false, count: m), cBlank = [Bool](repeating: true, count: m)
            for g in 0..<m {
                for t in 0..<k {
                    cx[g] += x[g * k + t]; cy[g] += y[g * k + t]
                    if changed[g * k + t] { cChanged[g] = true }
                    if !blank[g * k + t] { cBlank[g] = false }
                }
            }
            let minCoarse = max(4, minPairs / k)
            var scored: [(d: Int, s: Double)] = []
            for d in -(m - 1) ..< m {
                guard m - abs(d) >= minOverlap / k else { continue }
                if let s = Self.correlation(cx, cy, cChanged, cBlank, d, minPairs: minCoarse) { scored.append((d, s)) }
            }
            // Local maxima, best first.
            let byD = Dictionary(uniqueKeysWithValues: scored.map { ($0.d, $0.s) })
            let peaks = scored.filter { p in (byD[p.d - 1] ?? -2) <= p.s && (byD[p.d + 1] ?? -2) <= p.s }
                .sorted { $0.s > $1.s }.prefix(3).map { $0.d * k }
            candidates = peaks.flatMap { p in ((p - k) ... (p + k)).filter { abs($0) < n } }
        }
        var best: (Int, Double)?
        for d in candidates where n - abs(d) >= minOverlap {
            guard let s = Self.correlation(x, y, changed, blank, d, minPairs: minPairs) else { continue }
            if best == nil || s > best!.1 || (s == best!.1 && abs(d) < abs(best!.0)) { best = (d, s) }
        }
        return best
    }

    /// Zero-normalised correlation of x[i] with y[i + d] over the pairs that say something: where
    /// either row changed, and (once the content has moved) where both are blank and stayed so.
    /// Rows with detail that stayed put on both sides (chrome) say nothing, and at no movement
    /// nor do blank ones: a flat composer would match itself perfectly.
    private static func correlation(_ x: [Double], _ y: [Double], _ changed: [Bool], _ blank: [Bool], _ d: Int,
                            minPairs: Int) -> Double? {
        let n = x.count
        let lo = max(0, -d), hi = min(n, n - d)
        guard hi - lo >= minPairs else { return nil }
        let blanks = d != 0
        var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0, count = 0
        x.withUnsafeBufferPointer { x in
            y.withUnsafeBufferPointer { y in
                changed.withUnsafeBufferPointer { c in
                    blank.withUnsafeBufferPointer { e in
                        for i in lo..<hi where c[i] || c[i + d] || (blanks && e[i] && e[i + d]) {
                            let p = x[i], q = y[i + d]
                            sa += p; sb += q; saa += p * p; sbb += q * q; sab += p * q
                            count += 1
                        }
                    }
                }
            }
        }
        guard count >= minPairs else { return nil }
        let c = Double(count)
        let va = saa - sa * sa / c, vb = sbb - sb * sb / c
        guard va > 1e-6 * c, vb > 1e-6 * c else { return nil }
        return (sab - sa * sb / c) / (va * vb).squareRoot()
    }

    /// The bands whose rows line up at offset `d`, or nil when they're under half the bands that
    /// have anything to say: a frame is placed by what most of it does. Rows that didn't change
    /// anywhere (chrome), rows one colour in the band on both sides, and band rows that didn't
    /// change on either side (something that stays put while the rest scrolls) say nothing. A band
    /// that says nothing is kept if it's blank; one with things that stay put is left out.
    private func mask(for d: Int, _ content: Range<Int>) -> BandMask? {
        var keep = [Bool](repeating: true, count: bands)
        var speaking = 0, agreeing = 0
        for b in 0..<bands {
            var agree = 0, disagree = 0, still = 0
            for i in content where content.contains(i + d) && !rowUnchanged[i] && !rowUnchanged[i + d] {
                if currentF!.bandUniform[i * bands + b] && lastF!.bandUniform[(i + d) * bands + b] { continue }
                let matches = same(i, i + d, singleMasks[b])
                // Unchanged on both sides yet not matching at the offset: it stayed put. (After a
                // small move, text that moved can look unchanged too, but it matches.)
                if !matches, bandUnchanged[i * bands + b] && bandUnchanged[(i + d) * bands + b] { still += 1; continue }
                if matches { agree += 1 } else { disagree += 1 }
            }
            // Detail that stayed put while the rest moved can't be compared row by row: leave the
            // band out, without it counting against the offset (a fixed sidebar mustn't veto it).
            guard agree + disagree > 0, still * Self.stillShare <= agree + disagree + still else {
                keep[b] = still == 0
                continue
            }
            speaking += 1
            if Double(agree) >= Self.minOverlapAgreement * Double(agree + disagree) { agreeing += 1 } else { keep[b] = false }
        }
        guard agreeing * 2 >= speaking, agreeing > 0 || speaking == 0 else { return nil }
        return keep.allSatisfy { $0 } ? fullMask : BandMask(keep, columns: bandColumns, leavesOutContent: true)
    }

    /// How far the content moved up (negative: down) and the chrome, or nil when the frame can't be
    /// placed. The bands' offset is tried first, then the offsets identical rows vote for; each must
    /// agree with the reference across the whole overlap, so one repeated element can't place it.
    private func placement(_ consensus: Int?, _ content: Range<Int>) -> (Int, (header: Int, footer: Int), BandMask)? {
        let h = frameHeight
        let features = currentF!, ref = lastF!
        func check(_ d: Int) -> (Int, (header: Int, footer: Int), BandMask)? {
            guard let mask = mask(for: d, content) else { return nil }
            let found = measureChrome(d, mask)
            guard found.header + found.footer + abs(d) < h else { return nil }
            // Checked over everything shown to be out of step, not the generous chrome, so a
            // repeated element can't slip through on a few rows.
            let strict = strictChrome(d, mask)
            return overlapAgrees(d, strict, mask) ? (d, found, mask) : nil
        }
        // The bands can be a row or two out (correlation peaks are broad): try either side too.
        if let consensus {
            let near = (1 ... Self.voteTolerance).flatMap { [consensus + $0, consensus - $0] }
            for d in [consensus] + near where d != 0 {
                if let placed = check(d) { return placed }
            }
        }

        var positions: [UInt64: [Int]] = [:]
        for (j, hash) in ref.hashes.enumerated() { positions[hash, default: []].append(j) }
        // Once the chrome is known, only content counts: a row that lands in the header or the
        // footer can never match, and counting it would drown a long move's real votes.
        var eligible: [Int] = []
        var votes: [Int: Int] = [:]
        for i in content where !rowUnchanged[i] && !features.uniform[i] {
            guard let found = positions[features.hashes[i]] else {
                eligible.append(i)
                continue
            }
            guard found.count <= Self.maxRepeats else { continue }
            eligible.append(i)
            for j in found where j != i && content.contains(j) { votes[j - i, default: 0] += 1 }
        }
        let ranked = votes.sorted { $0.value != $1.value ? $0.value > $1.value : abs($0.key) < abs($1.key) }
        for (d, count) in ranked where count >= Self.minVotes && abs(d - (consensus ?? .max / 2)) > Self.voteTolerance {
            // A row that lands on one that didn't change in place (chrome, before the first move has
            // measured it) could never match: it's no evidence against this offset.
            let candidates = eligible.lazy.filter { content.contains($0 + d) && !self.rowUnchanged[$0 + d] }.count
            guard Double(count) >= Self.minAgreement * Double(max(candidates, 1)) else { continue }
            if let placed = check(d) { return placed }
        }
        return nil
    }

    /// Whether the frame looks half drawn: apps redraw a scrolling view in pieces, so part of it
    /// can still show the reference while the rest has moved by `d`. Of the rows that were content
    /// last time and have detail, too many haven't changed and don't match at the offset. Rows
    /// exactly like the next one (blank lines in a box) are left out: they'd stay put anyway.
    /// Needs the last move's chrome, so it can tell those rows from the chrome.
    private func halfDrawn(_ d: Int, _ mask: BandMask, _ content: Range<Int>) -> Bool {
        guard d != 0, lastChrome != nil else { return false }
        let hashes = currentF!.hashes
        var stale = 0, detailed = 0
        for y in content where y + 1 < frameHeight && hashes[y] != hashes[y + 1] && !isUniform(y, mask, inLast: false) {
            detailed += 1
            if isUnchanged(y, mask), !(content.contains(y + d) && same(y, y + d, mask)) { stale += 1 }
        }
        return Double(stale) > Self.staleShare * Double(max(detailed, 1))
    }

    /// The rows at the top and bottom not shown to move with the content. Screen row y is content
    /// only on evidence: it has detail, it changed, and it matches the other frame at offset `d`.
    /// Solid rows and rows that didn't change are no evidence, so padding the colour of the page
    /// counts as chrome: erring tall is safe (see the type's notes), erring short is not.
    private func measureChrome(_ d: Int, _ mask: BandMask) -> (header: Int, footer: Int) {
        let h = frameHeight
        func isContent(_ y: Int) -> Bool {
            guard !isUnchanged(y, mask) else { return false }
            // This frame's row y shows up at y + d in the last one, or the last one's row y at y - d here.
            if (0..<h).contains(y + d), !isUniform(y, mask, inLast: false), same(y, y + d, mask) { return true }
            if (0..<h).contains(y - d), !isUniform(y, mask, inLast: true), same(y - d, y, mask) { return true }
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
    private func strictChrome(_ d: Int, _ mask: BandMask) -> (header: Int, footer: Int) {
        let h = frameHeight
        var header = 0
        var i = max(0, -d)
        while i < h, i + d < h, !same(i, i + d, mask) { header += 1; i += 1 }
        var footer = 0
        i = min(h, h - d) - 1
        while i >= 0, i + d >= 0, !same(i, i + d, mask) { footer += 1; i -= 1 }
        return (header, footer)
    }

    /// Whether the frame, shifted by `d`, matches the reference wherever either has something in
    /// it, inside the content (between the chrome) and leaving out rows that didn't change.
    private func overlapAgrees(_ d: Int, _ chrome: (header: Int, footer: Int), _ mask: BandMask) -> Bool {
        let h = frameHeight
        let content = chrome.header ..< (h - chrome.footer)
        var agree = 0, disagree = 0
        // A row that didn't change in place (on either side) is chrome or still content: it can't
        // vouch for an offset or against it. A solid composer is the usual case.
        for i in content where content.contains(i + d) && !isUnchanged(i, mask) && !isUnchanged(i + d, mask)
            && (!isUniform(i, mask, inLast: false) || !isUniform(i + d, mask, inLast: true)) {
            if same(i, i + d, mask) { agree += 1 } else { disagree += 1 }
        }
        return agree >= Self.minVotes && Double(agree) >= Self.minOverlapAgreement * Double(agree + disagree)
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
