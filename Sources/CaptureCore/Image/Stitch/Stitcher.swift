import CoreGraphics
import Foundation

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

    let rowBytes: Int
    /// Column ranges of the bands, and a mask for all of them and for each one.
    private let bandColumns: [Range<Int>]
    private let fullMask: BandMask
    private let singleMasks: [BandMask]
    /// The first frame, held as it is until the first move shows what's chrome and what's content.
    private(set) var first: StitchFrame?
    /// The last move's chrome, which limits which rows vote on the next one.
    private var lastChrome: (header: Int, footer: Int)?
    private(set) var headerPixels: [UInt8] = []
    private(set) var footerPixels: [UInt8] = []
    /// Content added above the start, as blocks in the order they were added (nearest first).
    private(set) var above: [[UInt8]] = []
    private var aboveRows = 0
    /// Content from the start down.
    private(set) var below: [UInt8] = []
    private var shift = 0
    /// Where (in body rows) the frames that gave the header and footer had their top and bottom.
    private var headerEdge = 0
    private var footerEdge = 0
    /// The reference (last accepted frame), with what's known of it.
    private var last: StitchFrame?
    private var lastF: FrameFeatures?
    private var movedUp = false
    /// Frames in a row held back (half drawn or not placed), and the latest of them.
    private var heldInARow = 0
    private var held: StitchFrame?
    /// How far the held frame moved from the reference, if it could be placed.
    private var heldMove: Int?
    /// How many frames have become the reference.
    private var accepted = 0
    /// Kept by `Stitcher+Output`.
    var preview = PreviewStrip()
    /// Kept by `Stitcher+Output`.
    var previewWidth = 240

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
        var matcher = BandMatcher(width: width, rowBytes: rowBytes, bandColumns: bandColumns, fullMask: fullMask,
                                  singleMasks: singleMasks, last: last!, lastF: lastF!, current: frame, currentF: features)
        let h = frameHeight
        // Which rows (and band rows) didn't change: rows are independent, so over the cores.
        var unchanged = [Bool](repeating: false, count: h), unchangedBands = [Bool](repeating: false, count: h * bands)
        // (The workers only read the frames and their features, and write their own rows.)
        unchanged.withUnsafeMutableBufferPointer { rowFlags in
            unchangedBands.withUnsafeMutableBufferPointer { cells in
                inChunks(of: h) { chunk in
                    for y in chunk {
                        rowFlags[y] = matcher.same(y, y, fullMask)
                        for b in 0..<bands { cells[y * bands + b] = rowFlags[y] || matcher.same(y, y, singleMasks[b]) }
                    }
                }
            }
        }
        matcher.rowUnchanged = unchanged
        matcher.bandUnchanged = unchangedBands
        if !unchanged.contains(false) { return .done(.unchanged, move: 0) }
        let measure = ChromeMeasure(matcher: matcher, frameHeight: frameHeight, lastChrome: lastChrome)

        let content = lastChrome.map { $0.header ..< (h - $0.footer) } ?? 0 ..< h
        // The bands look at the whole frame: they skip rows that didn't change, and the chrome errs
        // tall (a blank end of the page reads as footer), so the content range can be far too short.
        let consensus = matcher.bandConsensus(0 ..< h)
        if consensus == 0 {
            // The bands agree nothing moved: something changed in place. It's the new reference
            // (and, before the first move, what the image shows).
            if first != nil { first = frame }
            accept(frame, features)
            return .done(.unchanged, move: 0)
        }
        guard let (d, chrome, mask) = measure.placement(consensus, content) else {
            // Nothing placed it: a small change (in rows and columns) happened in place, a big one
            // is a gap. Count only band rows with something in them (in either frame): on a mostly
            // blank page, blank rows match anywhere and would hide that the content has gone.
            var informative = 0, changed = 0
            for k in 0..<(h * bands) where !features.bandUniform[k] || !lastF!.bandUniform[k] {
                informative += 1
                if !unchangedBands[k] { changed += 1 }
            }
            if Double(changed) <= Self.inPlaceShare * Double(max(informative, 1)) { return .done(.unchanged, move: nil) }
            return .unplaced
        }

        // A frame half drawn, or with columns left out of the match (drawn a frame behind the rest,
        // or something that stays put), would poison the reference: wait for a whole one.
        if mayHold, mask.leavesOutContent || measure.halfDrawn(d, mask, content) { return .wantsHold(move: d) }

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
}
