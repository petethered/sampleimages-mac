import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

struct ImageAnalyzerTests {
    @Test func ocrReadsRenderedText() async {
        let result = await VisionAnalyzer().analyze(Fixtures.text("Error 502 Bad Gateway"))
        #expect(result.ocr.contains("502"))
        #expect(result.ocr.contains("Bad Gateway"))
    }

    @Test func classificationReturnsAtMostTenTags() async {
        let result = await VisionAnalyzer().analyze(Fixtures.text("Error 502 Bad Gateway"))
        #expect(result.tags.count <= 10)
        #expect(result.tags.allSatisfy { !$0.contains("_") })
    }

    @Test func blankImageGivesEmptyText() async {
        let result = await VisionAnalyzer().analyze(Fixtures.blocks())
        #expect(result.ocr.isEmpty)
    }

    @Test func shortImageIsOneTile() {
        #expect(VisionAnalyzer.tiles(width: 1200, height: 1800) == [OCRTile(crop: 0 ..< 1800, owned: 0 ..< 1800)])
    }

    @Test func tallImageTilesPartitionRows() {
        let tiles = VisionAnalyzer.tiles(width: 1600, height: 20_000)
        #expect(tiles.count > 1)
        #expect(tiles.first?.owned.lowerBound == 0)
        #expect(tiles.last?.owned.upperBound == 20_000)
        for (a, b) in zip(tiles, tiles.dropFirst()) { #expect(a.owned.upperBound == b.owned.lowerBound) }
        for t in tiles {
            #expect(t.owned.count <= 1600)
            #expect(t.crop.lowerBound == max(0, t.owned.lowerBound - 64))
            #expect(t.crop.upperBound == min(20_000, t.owned.upperBound + 64))
        }
    }

    @Test func tallImageReadsTopToBottomOnce() async {
        let image = Fixtures.textAt([("FIRST", top: 100), ("BOUNDARY", top: 985), ("LAST", top: 5000)], width: 1000, height: 5200)
        let ocr = await VisionAnalyzer().analyze(image).ocr
        let first = ocr.range(of: "FIRST"), last = ocr.range(of: "LAST")
        #expect(first != nil && last != nil)
        if let first, let last { #expect(first.lowerBound < last.lowerBound) }
        #expect(ocr.components(separatedBy: "BOUNDARY").count == 2)
    }
}
