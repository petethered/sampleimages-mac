import CoreGraphics
@testable import CaptureCore

public struct FakeAnalyzer: ImageAnalyzing {
    public func analyze(_ image: CGImage) async -> ImageAnalysis { ImageAnalysis(ocr: "Error 502", tags: ["terminal"]) }
}
