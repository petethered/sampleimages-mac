import CoreGraphics
import Foundation
import Vision

/// What's in an image, found on the Mac before upload.
public struct ImageAnalysis: Sendable, Equatable {
    public var ocr: String
    public var tags: [String]

    public init(ocr: String, tags: [String]) {
        self.ocr = ocr
        self.tags = tags
    }

    public static let empty = ImageAnalysis(ocr: "", tags: [])
}

public protocol ImageAnalyzing: Sendable {
    func analyze(_ image: CGImage) async -> ImageAnalysis
}

/// On-device text recognition and classification with Vision. Never throws: a failed
/// request just contributes nothing.
public struct VisionAnalyzer: ImageAnalyzing {
    public static let tagConfidence: Float = 0.5
    public static let maxTags = 10

    public init() {}

    public func analyze(_ image: CGImage) async -> ImageAnalysis {
        await Task.detached(priority: .utility) { Self.run(image) }.value
    }

    private static func run(_ image: CGImage) -> ImageAnalysis {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = true
        text.automaticallyDetectsLanguage = true
        let classify = VNClassifyImageRequest()

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([text])
        try? handler.perform([classify])

        let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let tags = (classify.results ?? [])
            .filter { $0.confidence >= tagConfidence }
            .sorted { $0.confidence > $1.confidence }
            .prefix(maxTags)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        return ImageAnalysis(ocr: lines.joined(separator: "\n"), tags: Array(tags))
    }
}
