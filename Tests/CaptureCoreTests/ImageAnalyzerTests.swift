import Foundation
import Testing
@testable import CaptureCore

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
}
