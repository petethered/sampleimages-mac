import AppKit
import ImageIO

/// Decoded, downsampled pictures for `CaptureImage`, keyed by file and its modification date.
@MainActor
enum CaptureImageCache {
    /// Wider than the menu's widest picture at 2x.
    nonisolated private static let maxWidth = 1_000
    private static let limit = 80
    private static var cache: [String: NSImage] = [:]
    private static var order: [String] = []

    static func image(at url: URL) async -> NSImage? {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let key = "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)"
        if let hit = cache[key] { return hit }
        let decoded = await Task.detached(priority: .userInitiated) { decode(url) }.value
        guard let cgImage = decoded else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache[key] = image
        order.append(key)
        if order.count > limit { cache[order.removeFirst()] = nil }
        return image
    }

    /// Scaled so the width is at most `maxWidth`, keeping the aspect ratio (the longest edge sets
    /// the thumbnail size, so a tall capture needs a proportionally larger one).
    nonisolated private static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let scale = min(1, Double(maxWidth) / Double(width))
        let longest = Int((Double(max(width, height)) * scale).rounded(.up))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: longest]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
