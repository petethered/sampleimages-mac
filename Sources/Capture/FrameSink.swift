import CaptureCore
import CoreMedia
import Foundation
import ScreenCaptureKit

/// A CGImage that can cross to the main actor (it's immutable).
struct SendableImage: @unchecked Sendable {
    let image: CGImage?
}

/// What the panel needs after a frame.
struct StitchSnapshot: Sendable {
    let height: Int
    let hasGap: Bool
    let gapAtTop: Bool
    let reachedLimit: Bool
    let moved: Bool
    let preview: SendableImage
}

/// Receives ScreenCaptureKit frames on its own queue and stitches them. All stitcher access
/// happens on `queue`.
final class FrameSink: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.meezer.capturesampleimages.stitch", qos: .userInitiated)
    private let publish: @Sendable (StitchSnapshot) -> Void
    private var stitcher: Stitcher?
    private var lastPublished = Date.distantPast
    private var moved = false
    private var refreshScheduled = false
    /// Preview refreshes at most this often (gap and limit changes go at once).
    static let publishInterval: TimeInterval = 0.125
    /// The preview's pixel width: the whole image is shrunk to fit it.
    static let previewWidth = 400

    /// Diagnostics: where every frame is saved as a numbered PNG, or nil (the usual case).
    private let diagnostics: URL?
    private var saved = 0
    private let saving = DispatchQueue(label: "com.meezer.capturesampleimages.stitch-diagnostics", qos: .utility)
    /// At most this many frames are saved per capture.
    static let maxSavedFrames = 900

    init(diagnostics: URL? = nil, publish: @escaping @Sendable (StitchSnapshot) -> Void) {
        self.diagnostics = diagnostics
        self.publish = publish
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let frame = Self.frame(from: sampleBuffer) else { return }
        if let diagnostics, saved < Self.maxSavedFrames {
            let file = diagnostics.appending(path: String(format: "%04d.png", saved))
            saved += 1
            saving.async { try? frame.pngData()?.write(to: file) }
        }
        let stitcher = self.stitcher ?? Stitcher(width: frame.width, height: frame.height)
        self.stitcher = stitcher
        guard frame.width == stitcher.width, frame.height == stitcher.frameHeight else { return }
        let hadGap = stitcher.hasGap, wasLimited = stitcher.reachedLimit
        let outcome = stitcher.add(frame)
        switch outcome {
        case .appended, .alreadyCaptured: moved = true
        default: break
        }
        let now = Date()
        let urgent = outcome == .started || hadGap != stitcher.hasGap || wasLimited != stitcher.reachedLimit
        guard urgent || now.timeIntervalSince(lastPublished) >= Self.publishInterval else {
            // Frames stop when the scrolling does: make sure the last one reaches the panel.
            if !refreshScheduled {
                refreshScheduled = true
                queue.asyncAfter(deadline: .now() + Self.publishInterval) { [self] in
                    refreshScheduled = false
                    sendSnapshot(stitcher)
                }
            }
            return
        }
        sendSnapshot(stitcher)
    }

    private func sendSnapshot(_ stitcher: Stitcher) {
        lastPublished = Date()
        publish(StitchSnapshot(height: stitcher.height, hasGap: stitcher.hasGap, gapAtTop: stitcher.gapAtTop,
                               reachedLimit: stitcher.reachedLimit, moved: moved,
                               preview: SendableImage(image: stitcher.preview(maxWidth: Self.previewWidth))))
    }

    /// The stitched PNG, made on the stitching queue after the last frame.
    func finish() async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.stitcher?.pngData()) }
        }
    }

    /// A complete frame's pixels, row by row (the buffer's rows can be padded).
    private static func frame(from sampleBuffer: CMSampleBuffer) -> StitchFrame? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sampleBuffer.imageBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowBytes = width * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        pixels.withUnsafeMutableBytes { dst in
            for row in 0..<height {
                memcpy(dst.baseAddress! + row * rowBytes, base + row * stride, rowBytes)
            }
        }
        return StitchFrame(width: width, height: height, pixels: pixels)
    }
}
