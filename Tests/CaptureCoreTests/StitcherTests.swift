import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

/// A tall "page" of rows, each a distinct seeded pattern unless marked blank. Frames are windows onto it.
private struct Page {
    let width: Int
    var rows: [[UInt8]]

    init(width: Int, rows count: Int, seed: UInt64 = 1, blank: [Range<Int>] = []) {
        self.width = width
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        rows = (0..<count).map { i in
            if blank.contains(where: { $0.contains(i) }) { return [UInt8](repeating: 255, count: width * 4) }
            // 61 random bytes tiled across the row: distinct per row, never one colour, cheap to make.
            // 61 so bands (16 px wide and up) don't all see the same pixels.
            let chunk: [UInt8] = (0..<61).map { _ in
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                return UInt8(truncatingIfNeeded: state)
            }
            return (0..<(width * 4)).map { chunk[$0 % 61] }
        }
    }

    func frame(at offset: Int, height: Int, header: [[UInt8]] = [], footer: [[UInt8]] = []) -> StitchFrame {
        let bodyHeight = height - header.count - footer.count
        let body = Array(rows[offset ..< offset + bodyHeight])
        return StitchFrame(width: width, height: height, pixels: (header + body + footer).flatMap { $0 })
    }

    func pixels(_ range: Range<Int>) -> [UInt8] { rows[range].flatMap { $0 } }
}

struct StitcherTests {
    @Test func steadyScrollIsExact() {
        let page = Page(width: 64, rows: 1200)
        let s = Stitcher(width: 64, height: 120)
        #expect(s.add(page.frame(at: 0, height: 120)) == .started)
        var offset = 37
        while offset <= 1000 {
            #expect(s.add(page.frame(at: offset, height: 120)) == .appended(37))
            offset += 37
        }
        let last = offset - 37
        #expect(s.height == last + 120)
        #expect(s.pixels == page.pixels(0 ..< last + 120))
        #expect(!s.hasGap)
        #expect(s.image()?.height == last + 120)
    }

    @Test func stickyHeaderAndFooterAppearOnce() {
        let body = Page(width: 48, rows: 800, seed: 2)
        let chrome = Page(width: 48, rows: 36, seed: 3)
        let header = Array(chrome.rows[0 ..< 20]), footer = Array(chrome.rows[20 ..< 36])
        let s = Stitcher(width: 48, height: 150)
        let bodyHeight = 150 - 36
        for offset in stride(from: 0, through: 500, by: 50) {
            s.add(body.frame(at: offset, height: 150, header: header, footer: footer))
        }
        let fresh = Stitcher(width: 48, height: 150)
        fresh.add(body.frame(at: 0, height: 150, header: header, footer: footer))
        #expect(fresh.add(body.frame(at: 50, height: 150, header: header, footer: footer)) == .appended(50))
        let expected = header.flatMap { $0 } + body.pixels(0 ..< 500 + bodyHeight) + footer.flatMap { $0 }
        #expect(s.height == 20 + 500 + bodyHeight + 16)
        #expect(s.pixels == expected)
    }

    @Test func revisitingAddsNothing() {
        let page = Page(width: 40, rows: 600, seed: 4)
        let s = Stitcher(width: 40, height: 100)
        let outcomes = [0, 40, 80, 40, 0, 40, 80, 120].map { s.add(page.frame(at: $0, height: 100)) }
        #expect(outcomes[3] == .alreadyCaptured)
        #expect(outcomes[4] == .alreadyCaptured)
        #expect(outcomes[5] == .alreadyCaptured)
        #expect(outcomes[6] == .alreadyCaptured)
        #expect(outcomes[7] == .appended(40))
        #expect(s.pixels == page.pixels(0 ..< 220))
    }

    @Test func reverseScrollAddsAboveExactly() {
        let page = Page(width: 64, rows: 1000, seed: 20)
        let s = Stitcher(width: 64, height: 120)
        #expect(s.add(page.frame(at: 800, height: 120)) == .started)
        var offset = 763
        while offset >= 0 {
            #expect(s.add(page.frame(at: offset, height: 120)) == .appended(37))
            offset -= 37
        }
        let top = offset + 37
        #expect(s.pixels == page.pixels(top ..< 920))
        #expect(!s.hasGap)
    }

    @Test func reverseScrollKeepsStickyHeaderAndFooterOnce() {
        let body = Page(width: 48, rows: 800, seed: 21)
        let chrome = Page(width: 48, rows: 36, seed: 22)
        let header = Array(chrome.rows[0 ..< 20]), footer = Array(chrome.rows[20 ..< 36])
        let s = Stitcher(width: 48, height: 150)
        let bodyHeight = 150 - 36
        for offset in stride(from: 500, through: 0, by: -50) {
            s.add(body.frame(at: offset, height: 150, header: header, footer: footer))
        }
        let expected = header.flatMap { $0 } + body.pixels(0 ..< 500 + bodyHeight) + footer.flatMap { $0 }
        #expect(s.pixels == expected)
    }

    @Test func downThenUpPastTheStart() {
        let page = Page(width: 40, rows: 900, seed: 23)
        let s = Stitcher(width: 40, height: 100)
        for offset in [300, 340, 380, 420, 460, 500, 440, 380, 320, 260, 200, 140, 80, 20, 0] {
            s.add(page.frame(at: offset, height: 100))
        }
        #expect(s.pixels == page.pixels(0 ..< 600))
        #expect(!s.hasGap)
    }

    @Test func previewIsTheWholeImageScaledDown() throws {
        let page = Page(width: 960, rows: 2000, seed: 24)
        let s = Stitcher(width: 960, height: 100)
        s.add(page.frame(at: 600, height: 100))
        let first = try #require(s.preview(maxWidth: 240))
        #expect(first.width == 240 && first.height == 25)
        for offset in [680, 760, 840, 920, 1000] { s.add(page.frame(at: offset, height: 100)) }
        for offset in stride(from: 920, through: 360, by: -80) { s.add(page.frame(at: offset, height: 100)) }
        #expect(s.height == 1100 - 360)
        let preview = try #require(s.preview(maxWidth: 240))
        #expect(preview.width == 240)
        #expect(abs(preview.height - s.height / 4) <= 2)
    }

    @Test func jumpBiggerThanAreaIsAGap() {
        let page = Page(width: 40, rows: 600, seed: 5)
        let s = Stitcher(width: 40, height: 100)
        s.add(page.frame(at: 0, height: 100))
        // A frame that can't be placed is held until it's confirmed: by more like it, or by the
        // scrolling stopping (`settle`).
        #expect(s.add(page.frame(at: 150, height: 100)) == .held)
        #expect(!s.hasGap)
        #expect(s.settle() == .lost)
        #expect(s.hasGap)
        #expect(s.height == 100)
        #expect(s.add(page.frame(at: 60, height: 100)) == .appended(60))
        #expect(!s.hasGap)
        s.add(page.frame(at: 100, height: 100))
        #expect(s.pixels == page.pixels(0 ..< 200))
    }

    @Test func identicalFramesAddNothing() {
        let page = Page(width: 32, rows: 100, seed: 6)
        let s = Stitcher(width: 32, height: 80)
        let frame = page.frame(at: 0, height: 80)
        #expect(s.add(frame) == .started)
        #expect(s.add(frame) == .unchanged)
        #expect(s.add(frame) == .unchanged)
        #expect(s.height == 80)
    }

    @Test func inPlaceChangeIsIgnored() {
        let page = Page(width: 32, rows: 100, seed: 7)
        let s = Stitcher(width: 32, height: 80)
        let frame = page.frame(at: 0, height: 80)
        s.add(frame)
        var changed = frame.pixels
        for row in [10, 11, 12] { for i in 0 ..< 32 * 4 { changed[row * 32 * 4 + i] ^= 0x5A } }
        #expect(s.add(StitchFrame(width: 32, height: 80, pixels: changed)) == .unchanged)
        #expect(!s.hasGap)
        #expect(s.pixels == frame.pixels)
    }

    @Test func blankStretchesStitchExactly() {
        let page = Page(width: 40, rows: 900, seed: 8, blank: [100 ..< 150, 300 ..< 350, 600 ..< 650])
        let s = Stitcher(width: 40, height: 120)
        for offset in stride(from: 0, through: 750, by: 30) {
            let before = s.height
            if case .appended(let n) = s.add(page.frame(at: offset, height: 120)) { #expect(n == s.height - before) }
        }
        #expect(s.pixels == page.pixels(0 ..< 870))
        #expect(!s.hasGap)
    }

    @Test func capsAt20000OrFiftyMegapixels() {
        #expect(Stitcher.maxHeight(forWidth: 100) == 20_000)
        #expect(Stitcher.maxHeight(forWidth: 2500) == 20_000)
        #expect(Stitcher.maxHeight(forWidth: 4000) == 12_500)
        #expect(Stitcher(width: 4000, height: 200).maxHeight == 12_500)
    }

    @Test func scrollingDownStopsAtTheCap() {
        let page = Page(width: 64, rows: 2000, seed: 9)
        let s = Stitcher(width: 64, height: 200, maxHeight: 1000)
        var last = StitchOutcome.started
        for offset in stride(from: 0, through: 1700, by: 110) { last = s.add(page.frame(at: offset, height: 200)) }
        #expect(s.height == 1000)
        #expect(s.reachedLimit)
        #expect(last == .reachedLimit)
        #expect(s.pixels == page.pixels(0 ..< 1000))
    }

    @Test func pngHasTheStitchedSize() throws {
        let page = Page(width: 64, rows: 400, seed: 11)
        let s = Stitcher(width: 64, height: 100)
        for offset in [0, 50, 100] { s.add(page.frame(at: offset, height: 100)) }
        let png = try #require(s.pngData())
        let size = try #require(Fixtures.size(of: png))
        #expect(size.width == 64 && size.height == 200)
    }

    /// Mostly blank content: blocks of 10 rows, each 4 shared "separator" rows plus unique rows.
    private func sparsePage(uniqueRows: Int = 6) -> Page {
        let width = 40
        var page = Page(width: width, rows: 600, seed: 12, blank: [0 ..< 600])
        let sep = Page(width: width, rows: 4, seed: 13).rows
        let unique = Page(width: width, rows: 600, seed: 14).rows
        for start in stride(from: 0, to: 590, by: 120) {
            for k in 0 ..< 4 { page.rows[start + k] = sep[k] }
            for k in 0 ..< uniqueRows { page.rows[start + 4 + k] = unique[start + k] }
        }
        return page
    }

    @Test func sparseFlickIsAGap() {
        let page = sparsePage()
        let s = Stitcher(width: 40, height: 200)
        s.add(page.frame(at: 0, height: 200))
        // Every non-blank row of the first frame has left the area: it must say so, not stay "unchanged".
        s.add(page.frame(at: 250, height: 200))
        #expect(s.settle() == .lost)
        #expect(s.hasGap)
    }

    @Test func repeatedElementDoesNotAlias() {
        let page = sparsePage(uniqueRows: 3)
        let s = Stitcher(width: 40, height: 150)
        s.add(page.frame(at: 0, height: 150))
        // Only the shared separator overlaps: placing it by the separator would be wrong.
        let frame = page.frame(at: 140, height: 150)
        let outcomes = (0 ..< 4).map { _ in s.add(frame) }
        #expect(outcomes == [.held, .held, .held, .lost])
        #expect(s.height == 150)
    }

    @Test func translucentFooterAppearsOnceAndContentIsClean() {
        let page = Page(width: 48, rows: 900, seed: 15)
        let bodyHeight = 134
        // A frosted footer: the content under it shows through, so its rows change as you scroll.
        func frame(_ o: Int) -> StitchFrame {
            let footer = page.rows[(o + bodyHeight) ..< (o + bodyHeight + 16)].map { $0.map { $0 ^ 0x80 } }
            return page.frame(at: o, height: 150, footer: footer)
        }
        let s = Stitcher(width: 48, height: 150)
        for o in stride(from: 0, through: 500, by: 50) { s.add(frame(o)) }
        let footer = page.rows[(500 + bodyHeight) ..< (500 + bodyHeight + 16)].flatMap { $0.map { $0 ^ 0x80 } }
        #expect(s.pixels == page.pixels(0 ..< 500 + bodyHeight) + footer)
    }

    @Test func longMoveUnderATallComposer() {
        // A 60-row composer leaves 70 rows of content; a 50-row move overlaps only 20 of them.
        let body = Page(width: 48, rows: 600, seed: 25)
        let chrome = Page(width: 48, rows: 80, seed: 26)
        let header = Array(chrome.rows[0 ..< 20]), footer = Array(chrome.rows[20 ..< 80])
        let s = Stitcher(width: 48, height: 150)
        s.add(body.frame(at: 0, height: 150, header: header, footer: footer))
        s.add(body.frame(at: 10, height: 150, header: header, footer: footer))
        #expect(s.add(body.frame(at: 60, height: 150, header: header, footer: footer)) == .appended(50))
        #expect(s.add(body.frame(at: 110, height: 150, header: header, footer: footer)) == .appended(50))
    }

    /// Chrome with solid padding: a grey band then a pattern on top, a pattern then a grey band below.
    private func paddedChrome() -> (header: [[UInt8]], footer: [[UInt8]]) {
        let pattern = Page(width: 48, rows: 50, seed: 27).rows
        let grey = [UInt8](repeating: 0x80, count: 48 * 4)
        return (Array(repeating: grey, count: 20) + pattern[0 ..< 20],
                Array(pattern[20 ..< 50]) + Array(repeating: grey, count: 30))
    }

    @Test func paddedChromeWithATinyFirstMoveDown() {
        let body = Page(width: 48, rows: 1200, seed: 28)
        let (header, footer) = paddedChrome()
        let s = Stitcher(width: 48, height: 600)
        for o in [0, 3, 63, 123, 183, 243] { s.add(body.frame(at: o, height: 600, header: header, footer: footer)) }
        let bodyHeight = 600 - 100
        #expect(s.pixels == header.flatMap { $0 } + body.pixels(0 ..< 243 + bodyHeight) + footer.flatMap { $0 })
    }

    @Test func paddedChromeWithATinyFirstMoveUp() {
        let body = Page(width: 48, rows: 2600, seed: 29)
        let (header, footer) = paddedChrome()
        let s = Stitcher(width: 48, height: 600)
        for o in [2000, 1997, 1937, 1877, 1817] { s.add(body.frame(at: o, height: 600, header: header, footer: footer)) }
        let bodyHeight = 600 - 100
        #expect(s.pixels == header.flatMap { $0 } + body.pixels(1817 ..< 2000 + bodyHeight) + footer.flatMap { $0 })
    }

    @Test func headerPaddingTheColourOfThePage() {
        // A white page under a header whose bottom 8 rows are white padding, scrolled up.
        let body = Page(width: 48, rows: 900, seed: 30, blank: [100 ..< 140, 400 ..< 430])
        let pattern = Page(width: 48, rows: 12, seed: 31).rows
        let white = [UInt8](repeating: 255, count: 48 * 4)
        let header = pattern + Array(repeating: white, count: 8)
        let s = Stitcher(width: 48, height: 200)
        for o in stride(from: 600, through: 0, by: -40) { s.add(body.frame(at: o, height: 200, header: header)) }
        #expect(s.pixels == header.flatMap { $0 } + body.pixels(0 ..< 600 + 180))
    }

    @Test func inPlaceChangeNextToTheHeaderAtTheFirstMove() {
        let body = Page(width: 48, rows: 600, seed: 32)
        let header = Page(width: 48, rows: 20, seed: 33).rows
        let s = Stitcher(width: 48, height: 150)
        var first = body.frame(at: 0, height: 150, header: header).pixels
        for k in 0 ..< 48 * 4 { first[20 * 48 * 4 + k] ^= 0x33 } // a hover highlight on the first content row
        s.add(StitchFrame(width: 48, height: 150, pixels: first))
        for o in [30, 60, 90] { s.add(body.frame(at: o, height: 150, header: header)) }
        let expected = Array(first[0 ..< 21 * 48 * 4]) + body.pixels(1 ..< 90 + 130)
        #expect(s.pixels == expected)
    }

    @Test func blankEndOfThePageIsKept() {
        // The last frames end in blank page that doesn't change between them, so it reads as chrome:
        // the image must still run to the last frame's bottom.
        let page = Page(width: 40, rows: 700, seed: 34, blank: [420 ..< 700])
        let s = Stitcher(width: 40, height: 150)
        for o in stride(from: 0, through: 350, by: 50) { s.add(page.frame(at: o, height: 150)) }
        #expect(s.height == 500)
        #expect(s.pixels == page.pixels(0 ..< 500))
    }

    /// Adds ±2 of noise to every colour byte, different in every frame: no row matches exactly.
    private func noisy(_ frame: StitchFrame, seed: UInt64) -> StitchFrame {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        let pixels = frame.pixels.enumerated().map { k, v -> UInt8 in
            if k % 4 == 3 { return v }
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return UInt8(clamping: Int(v) + Int(state % 5) - 2)
        }
        return StitchFrame(width: frame.width, height: frame.height, pixels: pixels)
    }

    @Test func nearlyMatchingFramesStillStitch() {
        let page = Page(width: 64, rows: 1200, seed: 35, blank: [300 ..< 340])
        let s = Stitcher(width: 64, height: 150)
        var seed: UInt64 = 1
        for o in stride(from: 0, through: 600, by: 40) {
            seed += 1
            #expect(s.add(noisy(page.frame(at: o, height: 150), seed: seed)) != .lost)
        }
        for o in stride(from: 560, through: 200, by: -60) {
            seed += 1
            #expect(s.add(noisy(page.frame(at: o, height: 150), seed: seed)) != .lost)
        }
        #expect(!s.hasGap)
        #expect(s.height == 750)
        let expected = page.pixels(0 ..< 750)
        #expect(zip(s.pixels, expected).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }

    @Test func lightGreyComposerOnAWhitePage() {
        // A flat #EEEEEE composer under a page with white stretches: grey isn't white plus noise.
        let page = Page(width: 48, rows: 900, seed: 36, blank: [150 ..< 170, 420 ..< 440])
        let grey = [UInt8](repeating: 0xEE, count: 48 * 4)
        let footer = Array(repeating: grey, count: 70)
        let s = Stitcher(width: 48, height: 160)
        for o in stride(from: 0, through: 600, by: 60) { s.add(page.frame(at: o, height: 160, footer: footer)) }
        #expect(!s.hasGap)
        #expect(s.pixels == page.pixels(0 ..< 690) + footer.flatMap { $0 })
    }

    /// Brightens columns `cols` of rows `rows` by `by` (a bubble shaded as it moves, a hover).
    private func shaded(_ frame: StitchFrame, rows: Range<Int>, cols: Range<Int>, by: Int) -> StitchFrame {
        var px = frame.pixels
        for y in rows { for x in cols { for c in 0 ..< 3 {
            let k = (y * frame.width + x) * 4 + c
            px[k] = UInt8(clamping: Int(px[k]) + by)
        } } }
        return StitchFrame(width: frame.width, height: frame.height, pixels: px)
    }

    @Test func inPlaceChangeOverManyRowsIsNotAGap() {
        // Half the rows change in place (a quarter of the width), then the page scrolls: that's a
        // change in place, not "scrolled too far".
        let page = Page(width: 64, rows: 600, seed: 38)
        let s = Stitcher(width: 64, height: 120)
        s.add(page.frame(at: 0, height: 120))
        let changed = shaded(page.frame(at: 0, height: 120), rows: 40 ..< 100, cols: 40 ..< 64, by: 24)
        #expect(s.add(changed) == .unchanged)
        #expect(!s.hasGap)
        for o in stride(from: 30, through: 150, by: 30) {
            #expect(s.add(page.frame(at: o, height: 120)) == .appended(30))
        }
        #expect(s.height == 270)
        #expect(!s.hasGap)
    }

    /// Frames of `page` with a block that stays put on screen (columns `cols`, rows `rows`) while
    /// the page scrolls under it.
    private func withFloatingBlock(_ frame: StitchFrame, rows: Range<Int>, cols: Range<Int>) -> StitchFrame {
        let block = Page(width: frame.width, rows: frame.height, seed: 99)
        var px = frame.pixels
        for y in rows { for x in cols { for c in 0 ..< 4 {
            px[(y * frame.width + x) * 4 + c] = block.rows[y][x * 4 + c]
        } } }
        return StitchFrame(width: frame.width, height: frame.height, pixels: px)
    }

    /// The columns outside `cols`, row by row.
    private func columns(_ pixels: [UInt8], width: Int, outside cols: Range<Int>) -> [UInt8] {
        var out: [UInt8] = []
        for row in stride(from: 0, to: pixels.count, by: width * 4) {
            for x in 0 ..< width where !cols.contains(x) {
                let k = row + x * 4
                out += pixels[k ..< k + 4]
            }
        }
        return out
    }

    @Test func aFloatingBlockThatDoesNotScrollIsOutvoted() {
        let page = Page(width: 64, rows: 900, seed: 39)
        let cols = 48 ..< 64
        let s = Stitcher(width: 64, height: 120)
        for o in stride(from: 0, through: 300, by: 30) {
            let outcome = s.add(withFloatingBlock(page.frame(at: o, height: 120), rows: 50 ..< 120, cols: cols))
            #expect(outcome != .lost)
        }
        s.settle()
        #expect(!s.hasGap)
        #expect(s.height == 420)
        #expect(columns(s.pixels, width: 64, outside: cols) == columns(page.pixels(0 ..< 420), width: 64, outside: cols))
    }

    @Test func noisyFramesUnderAFloatingBlockStitchBothWays() {
        let page = Page(width: 96, rows: 1200, seed: 40, blank: [300 ..< 330])
        let cols = 64 ..< 80
        let s = Stitcher(width: 96, height: 150)
        var seed: UInt64 = 100
        let offsets = Array(stride(from: 400, through: 700, by: 50)) + Array(stride(from: 650, through: 100, by: -55))
        for o in offsets {
            seed += 1
            let frame = noisy(withFloatingBlock(page.frame(at: o, height: 150), rows: 40 ..< 150, cols: cols), seed: seed)
            #expect(s.add(frame) != .lost)
        }
        s.settle()
        #expect(!s.hasGap)
        #expect(s.height == 750)
        let expected = columns(page.pixels(100 ..< 850), width: 96, outside: cols)
        #expect(zip(columns(s.pixels, width: 96, outside: cols), expected).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }

    @Test func aHalfDrawnFrameIsHeld() {
        // Mid-scroll, the app has redrawn only the top half: the bottom half still shows the last
        // frame. It's held, not stitched, and the next whole frame places normally.
        let page = Page(width: 64, rows: 900, seed: 41)
        let s = Stitcher(width: 64, height: 200)
        s.add(page.frame(at: 0, height: 200))
        s.add(page.frame(at: 40, height: 200))
        let stale = page.frame(at: 40, height: 200).pixels, fresh = page.frame(at: 100, height: 200).pixels
        let half = 100 * 64 * 4
        let torn = StitchFrame(width: 64, height: 200, pixels: Array(fresh[0 ..< half] + stale[half...]))
        #expect(s.add(torn) == .held)
        #expect(s.add(page.frame(at: 120, height: 200)) == .appended(80))
        #expect(s.add(page.frame(at: 160, height: 200)) == .appended(40))
        #expect(s.pixels == page.pixels(0 ..< 360))
        #expect(!s.hasGap)
    }

    /// Lines of "text" of uneven height with uneven blank space between, like a real page.
    private func textPage(width: Int, rows: Int, seed: UInt64) -> Page {
        var blank: [Range<Int>] = []
        var y = 0, state: UInt64 = 7
        while y < rows {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            y += 6 + Int((state >> 60) % 10)
            let gap = 3 + Int((state >> 50) % 6)
            blank.append(y ..< y + gap)
            y += gap
        }
        return Page(width: width, rows: rows, seed: seed, blank: blank)
    }

    /// Inverts every fourth pixel of the non-blank rows in `rows`: the lines are where they were,
    /// but they don't match (a redraw in progress).
    private func speckled(_ frame: StitchFrame, rows: Range<Int>) -> StitchFrame {
        var px = frame.pixels
        let rowBytes = frame.width * 4
        for r in rows where !px[(r * rowBytes) ..< ((r + 1) * rowBytes)].allSatisfy({ $0 == 255 }) {
            for x in stride(from: 0, to: frame.width, by: 4) { for c in 0 ..< 3 { px[r * rowBytes + x * 4 + c] ^= 0xFF } }
        }
        return StitchFrame(width: frame.width, height: frame.height, pixels: px)
    }

    @Test func aFrameWithUnfinishedRowsIsHeldThenAGapIfItLasts() {
        // Mid-scroll, a third of the frame's lines aren't finished (speckled, as if half redrawn):
        // the bands agree it moved, but the rows don't line up. It's held, up to a point.
        let page = textPage(width: 128, rows: 900, seed: 44)
        let s = Stitcher(width: 128, height: 200)
        s.add(page.frame(at: 0, height: 200))
        s.add(page.frame(at: 40, height: 200))
        let frame = speckled(page.frame(at: 100, height: 200), rows: 60 ..< 130)
        #expect(s.add(frame) == .held)
        #expect(!s.hasGap)
        #expect(s.add(page.frame(at: 120, height: 200)) == .appended(80))
        #expect(s.pixels == page.pixels(0 ..< 320))
        // Against that reference, the same unfinished frame again and again is a gap after a few.
        let outcomes = (0 ..< 5).map { _ in s.add(frame) }
        #expect(outcomes == [.held, .held, .held, .lost, .lost])
    }

    @Test func settlingPlacesAHeldFrame() {
        // The last frame before the scrolling stopped was held (half drawn) and nothing came after
        // it: settling takes it as it is rather than losing it.
        let page = Page(width: 64, rows: 900, seed: 46)
        let s = Stitcher(width: 64, height: 200)
        s.add(page.frame(at: 0, height: 200))
        s.add(page.frame(at: 40, height: 200))
        let stale = page.frame(at: 40, height: 200).pixels, fresh = page.frame(at: 100, height: 200).pixels
        let torn = StitchFrame(width: 64, height: 200, pixels: Array(fresh[0 ..< 100 * 256] + stale[(100 * 256)...]))
        #expect(s.add(torn) == .held)
        #expect(s.settle() == .appended(60))
        #expect(s.settle() == nil)
        #expect(s.height == 300)
    }

    @Test func columnsDrawnAFrameApartStillStitch() {
        // The app draws the right half a frame after the left: each frame's right half is where the
        // left half was a frame before. A frame that only catches the right half up is held, and
        // the next one is placed against it.
        let page = Page(width: 128, rows: 1200, seed: 47)
        func frame(left: Int, right: Int) -> StitchFrame {
            let l = page.frame(at: left, height: 200).pixels, r = page.frame(at: right, height: 200).pixels
            var px = l
            for y in 0 ..< 200 { px.replaceSubrange((y * 512 + 256) ..< (y * 512 + 512), with: r[(y * 512 + 256) ..< (y * 512 + 512)]) }
            return StitchFrame(width: 128, height: 200, pixels: px)
        }
        let s = Stitcher(width: 128, height: 200)
        s.add(frame(left: 0, right: 0))
        let steps = [(40, 0), (40, 40), (100, 40), (100, 100), (170, 100), (170, 170)]
        for (l, r) in steps { #expect(s.add(frame(left: l, right: r)) != .lost) }
        s.settle()
        #expect(!s.hasGap)
        #expect(s.height == 370)
        #expect(s.pixels == page.pixels(0 ..< 370))
    }

    @Test func bodyGrowingIntoTheFooterDoesNotRepeatIt() {
        // A long move leaves the bottom of the lowest frame unproven (the last frame was blank
        // there), so it's footer. A later, higher frame proves those rows are content: they move
        // from the footer to the body, never both.
        let page = Page(width: 64, rows: 900, seed: 48, blank: [160 ..< 200])
        let s = Stitcher(width: 64, height: 200)
        for o in [0, 150, 120] { s.add(page.frame(at: o, height: 200)) }
        s.settle()
        #expect(s.height == 350)
        #expect(s.pixels == page.pixels(0 ..< 350))
    }

    @Test func bodyGrowingIntoTheHeaderDoesNotRepeatIt() {
        let page = Page(width: 64, rows: 900, seed: 49, blank: [500 ..< 540])
        let s = Stitcher(width: 64, height: 200)
        for o in [500, 350, 380] { s.add(page.frame(at: o, height: 200)) }
        s.settle()
        #expect(s.height == 350)
        #expect(s.pixels == page.pixels(350 ..< 700))
    }

    @Test func aFrameHeldBeforeTheFirstMoveThenScrolledBack() {
        // The first move is held (a floating block leaves its columns out), then the page goes back
        // to the start: the far end is kept, and the next move still lands where it belongs.
        let page = Page(width: 64, rows: 900, seed: 50)
        let header = Page(width: 64, rows: 20, seed: 56).rows
        let cols = 48 ..< 64
        let s = Stitcher(width: 64, height: 140)
        for o in [0, 40, 0, 40, 80, 110] {
            s.add(withFloatingBlock(page.frame(at: o, height: 140, header: header), rows: 70 ..< 140, cols: cols))
        }
        s.settle()
        #expect(s.height == 250)
        let expected = header.flatMap { $0 } + page.pixels(0 ..< 230)
        #expect(columns(s.pixels, width: 64, outside: cols) == columns(expected, width: 64, outside: cols))
    }

    @Test func anInPlaceChangeBeforeTheFirstMoveIsWhatTheImageShows() {
        // Before anything moves, the whole frame changes in place: the image starts from the new
        // look, not the first frame's.
        // (Here: dimmed, as when a sheet darkens the window.)
        let page = textPage(width: 128, rows: 600, seed: 51)
        func dimmed(_ frame: StitchFrame) -> StitchFrame {
            StitchFrame(width: frame.width, height: frame.height, pixels: frame.pixels.enumerated().map { $0 % 4 == 3 ? $1 : $1 / 2 })
        }
        let s = Stitcher(width: 128, height: 120)
        s.add(page.frame(at: 0, height: 120))
        let redrawn = dimmed(page.frame(at: 0, height: 120))
        #expect(s.add(redrawn) == .unchanged)
        #expect(s.add(dimmed(page.frame(at: 30, height: 120))) == .appended(30))
        #expect(Array(s.pixels.prefix(120 * 512)) == redrawn.pixels)
    }

    @Test func scrollingUpStopsAtTheCap() {
        let page = Page(width: 64, rows: 2000, seed: 52)
        let s = Stitcher(width: 64, height: 100, maxHeight: 500)
        var last = StitchOutcome.started
        for o in stride(from: 1500, through: 0, by: -60) { last = s.add(page.frame(at: o, height: 100)) }
        s.settle()
        #expect(s.reachedLimit)
        #expect(last == .reachedLimit)
        #expect(s.height == 500)
        #expect(s.pixels == page.pixels(1100 ..< 1600))
    }

    @Test func framesThatChangeNothingDontUseUpTheHolds() {
        // A frame that can't be placed is held; the frames after it show nothing new. That mustn't
        // count against later frames: the next unplaced one is held too, not a gap.
        let page = Page(width: 64, rows: 600, seed: 53)
        let junk = Page(width: 64, rows: 120, seed: 54).frame(at: 0, height: 120)
        let s = Stitcher(width: 64, height: 120)
        let start = page.frame(at: 0, height: 120)
        s.add(start)
        for _ in 0 ..< 4 {
            #expect(s.add(junk) == .held)
            #expect(s.add(start) == .unchanged)
        }
        #expect(!s.hasGap)
    }

    @Test func aHeldFrameKeepsOnlyWhatItShows() {
        // A half-drawn frame went furthest, then the scrolling turned back: only rows it shows as
        // content are kept, not its stale half.
        let page = Page(width: 64, rows: 900, seed: 55)
        let s = Stitcher(width: 64, height: 200)
        s.add(page.frame(at: 0, height: 200))
        s.add(page.frame(at: 40, height: 200))
        let stale = page.frame(at: 40, height: 200).pixels, fresh = page.frame(at: 100, height: 200).pixels
        let torn = StitchFrame(width: 64, height: 200, pixels: Array(fresh[0 ..< 100 * 256] + stale[(100 * 256)...]))
        #expect(s.add(torn) == .held)
        s.add(page.frame(at: 80, height: 200))
        s.settle()
        #expect(s.pixels == page.pixels(0 ..< 280))
    }

    @Test func longFlicksUpAMostlyBlankPage() {
        // Scrolling up in big jumps where most of each frame is blank: the chrome errs very tall,
        // so a frame can land clear of the image. That's held or a gap, never a crash.
        let page = scatteredPage()
        for step in [210, 260, 300, 340] {
            let s = Stitcher(width: 64, height: 400)
            var o = 1400
            while o >= 0 {
                s.add(page.frame(at: o, height: 400))
                o -= step
            }
            s.settle()
            #expect(s.height >= 400)
        }
    }

    @Test(arguments: Array(1 ... 24) + [88, 89, 90]) func randomFlicksNeverCrash(seed: Int) {
        // Fast flicks both ways, sometimes half drawn, with lagging columns or a floating block, over
        // sparse and text-like pages: whatever the stitcher makes of them, it must not trap. Seeds
        // 12 and 88-90 trapped in 1.0.8; 3,000 seeds pass in a release build.
        let page = seed % 2 == 0 ? scatteredPage() : textPage(width: 64, rows: 1800, seed: UInt64(seed))
        var state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1
        func next(_ n: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % UInt64(n))
        }
        let h = 300, limit = min(page.rows.count, 1800) - h
        let s = Stitcher(width: 64, height: h)
        var o = next(limit)
        var previous = page.frame(at: o, height: h)
        for _ in 0 ..< 40 {
            o = max(0, min(limit, o + next(2 * h) - h))
            var frame = page.frame(at: o, height: h)
            switch next(6) {
            case 0:
                // Half drawn: the bottom part still shows the last frame.
                let cut = next(h) * 256
                frame = StitchFrame(width: 64, height: h, pixels: Array(frame.pixels[0 ..< cut] + previous.pixels[cut...]))
            case 1:
                // The right half a frame behind.
                var px = frame.pixels
                for y in 0 ..< h { px.replaceSubrange((y * 256 + 128) ..< (y * 256 + 256), with: previous.pixels[(y * 256 + 128) ..< (y * 256 + 256)]) }
                frame = StitchFrame(width: 64, height: h, pixels: px)
            case 2:
                frame = withFloatingBlock(frame, rows: (h / 2) ..< h, cols: 48 ..< 64)
            default:
                break
            }
            s.add(frame)
            previous = frame
            if next(6) == 0 { s.settle() }
        }
        s.settle()
        #expect(s.height >= h)
    }

    @Test func blankRowsInsideABorderAreNotHalfDrawn() {
        // A bordered box with blank lines: those rows look alike, so they're unchanged in place
        // after a move. That's not a half-drawn frame.
        var page = Page(width: 64, rows: 900, seed: 42)
        var bordered = [UInt8](repeating: 255, count: 64 * 4)
        for c in 0 ..< 3 { bordered[c] = 0; bordered[4 + c] = 0; bordered[63 * 4 + c] = 0; bordered[62 * 4 + c] = 0 }
        for r in 200 ..< 320 { page.rows[r] = bordered }
        let s = Stitcher(width: 64, height: 200)
        for o in stride(from: 0, through: 500, by: 25) {
            #expect(s.add(page.frame(at: o, height: 200)) != .lost)
        }
        #expect(s.pixels == page.pixels(0 ..< 700))
    }

    /// A mostly blank page: short runs of content at uneven spacing, blank in between.
    private func scatteredPage() -> Page {
        let gaps = [90, 140, 70, 160, 110, 130, 80, 150, 100, 120, 170, 60, 140, 90, 130]
        var blank: [Range<Int>] = []
        var y = 8
        for gap in gaps {
            blank.append(y ..< y + gap)
            y += gap + 8
        }
        return Page(width: 64, rows: y + 400, seed: 43, blank: blank)
    }

    @Test func longFlickAcrossAMostlyBlankPage() {
        // Flicked fast: the blank rows at the same place in both frames can't be shown to move, so
        // the chrome errs tall, yet the new rows must still be added.
        let page = scatteredPage()
        let s = Stitcher(width: 64, height: 400)
        for o in [0, 12, 240, 500, 760, 1010, 1220] {
            #expect(s.add(page.frame(at: o, height: 400)) != .lost)
        }
        #expect(!s.hasGap)
        #expect(s.pixels == page.pixels(0 ..< 1620))
    }

    @Test func aFrameSavesAsPNG() throws {
        let frame = Page(width: 30, rows: 20, seed: 37).frame(at: 0, height: 20)
        let png = try #require(frame.pngData())
        let size = try #require(Fixtures.size(of: png))
        #expect(size.width == 30 && size.height == 20)
    }
}
