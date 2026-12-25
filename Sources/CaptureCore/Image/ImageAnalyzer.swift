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

    /// Vision's own queue. A request blocks its thread until it's done (seconds on a tall image), so
    /// it mustn't run on Swift's cooperative pool, which has only a thread per core: a few requests
    /// at once there stalled every other task (it hung CI on a 3-core runner).
    private static let queue = DispatchQueue(label: "com.meezer.capturesampleimages.vision", qos: .utility,
                                             attributes: .concurrent)

    public func analyze(_ image: CGImage) async -> ImageAnalysis {
        // Off the caller's actor (often the main one) and off the cooperative pool.
        await withCheckedContinuation { continuation in
            Self.queue.async { continuation.resume(returning: Self.run(image)) }
        }
    }

    private static func run(_ image: CGImage) -> ImageAnalysis {
        let tiles = tiles(width: image.width, height: image.height)
        var lines: [String] = []
        for tile in tiles {
            guard let crop = image.cropping(to: CGRect(x: 0, y: tile.crop.lowerBound, width: image.width,
                                                       height: tile.crop.count)) else { continue }
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = true
            text.automaticallyDetectsLanguage = true
            try? VNImageRequestHandler(cgImage: crop, options: [:]).perform([text])
            // Keep each line once: in the tile that owns its centre. Vision's boxes start bottom-left.
            let found = (text.results ?? []).compactMap { obs -> (row: Double, text: String)? in
                guard let string = obs.topCandidates(1).first?.string else { return nil }
                let row = Double(tile.crop.lowerBound) + (1 - obs.boundingBox.midY) * Double(tile.crop.count)
                return tile.owned.contains(Int(row)) ? (row, string) : nil
            }
            lines += found.sorted { $0.row < $1.row }.map(\.text)
        }

        // Classification looks at the top of a tall image (the whole of a normal one).
        let classify = VNClassifyImageRequest()
        let top = tiles[0].crop
        if let head = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: top.count)) { try? VNImageRequestHandler(cgImage: head, options: [:]).perform([classify]) }
        let tags = (classify.results ?? [])
            .filter { $0.confidence >= tagConfidence }
            .sorted { $0.confidence > $1.confidence }
            .prefix(maxTags)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        return ImageAnalysis(ocr: lines.joined(separator: "\n"), tags: Array(tags))
    }

    /// Rows past each tile's own that it also reads, so a line crossing a seam is whole in one tile.
    static let tileOverlap = 64

    /// Vision reads very tall images poorly. An image up to twice as tall as `max(width, 1000)` is
    /// read whole; a taller one in tiles that tall. Each tile owns a band of rows; the bands cover
    /// the image top to bottom.
    static func tiles(width: Int, height: Int) -> [OCRTile] {
        let side = max(width, 1000)
        guard height > 2 * side else { return [OCRTile(crop: 0 ..< height, owned: 0 ..< height)] }
        return stride(from: 0, to: height, by: side).map { lo in
            let hi = min(lo + side, height)
            return OCRTile(crop: max(0, lo - tileOverlap) ..< min(height, hi + tileOverlap), owned: lo ..< hi)
        }
    }
}

/// A band of a tall image read on its own: `crop` is what Vision sees, `owned` the rows whose lines it keeps.
struct OCRTile: Equatable {
    let crop: Range<Int>
    let owned: Range<Int>
}
