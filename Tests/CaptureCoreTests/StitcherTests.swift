import Foundation
import Testing
@testable import CaptureCore

/// A tall "page" of rows, each a distinct seeded pattern unless marked blank. Frames are windows onto it.
private struct Page {
    let width: Int
    var rows: [[UInt8]]

    init(width: Int, rows count: Int, seed: UInt64 = 1, blank: [Range<Int>] = []) {
        self.width = width
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        rows = (0..<count).map { i in
            if blank.contains(where: { $0.contains(i) }) { return [UInt8](repeating: 255, count: width * 4) }
            // 64 random bytes tiled across the row: distinct per row, never one colour, cheap to make.
            let chunk: [UInt8] = (0..<64).map { _ in
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                return UInt8(truncatingIfNeeded: state)
            }
            return (0..<(width * 4)).map { chunk[$0 % 64] }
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
        #expect(s.add(page.frame(at: 150, height: 100)) == .lost)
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

    @Test func narrowAreaCapsAt20000() {
        #expect(Stitcher.maxHeight(forWidth: 100) == 20_000)
        let page = Page(width: 100, rows: 25_000, seed: 9)
        let s = Stitcher(width: 100, height: 200)
        var last = StitchOutcome.started
        for offset in stride(from: 0, through: 24_700, by: 110) { last = s.add(page.frame(at: offset, height: 200)) }
        #expect(s.height == 20_000)
        #expect(s.reachedLimit)
        #expect(last == .reachedLimit)
        #expect(s.pixels == page.pixels(0 ..< 20_000))
    }

    @Test func wideAreaCapsAt50Megapixels() {
        #expect(Stitcher.maxHeight(forWidth: 4000) == 12_500)
        let page = Page(width: 4000, rows: 13_000, seed: 10)
        let s = Stitcher(width: 4000, height: 200)
        for offset in stride(from: 0, through: 12_700, by: 190) { s.add(page.frame(at: offset, height: 200)) }
        #expect(s.height == 12_500)
        #expect(s.reachedLimit)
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
        #expect(s.add(page.frame(at: 250, height: 200)) == .lost)
        #expect(s.hasGap)
    }

    @Test func repeatedElementDoesNotAlias() {
        let page = sparsePage(uniqueRows: 3)
        let s = Stitcher(width: 40, height: 150)
        s.add(page.frame(at: 0, height: 150))
        // Only the shared separator overlaps: placing it by the separator would be wrong.
        let outcome = s.add(page.frame(at: 140, height: 150))
        #expect(outcome == .lost)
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

    @Test func aFrameSavesAsPNG() throws {
        let frame = Page(width: 30, rows: 20, seed: 37).frame(at: 0, height: 20)
        let png = try #require(frame.pngData())
        let size = try #require(Fixtures.size(of: png))
        #expect(size.width == 30 && size.height == 20)
    }
}
