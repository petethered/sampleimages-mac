import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image bytes ready to upload, plus what the app needs to know about them.
public struct NormalizedImage: Sendable, Equatable {
    public var data: Data
    public var mime: String
    public var ext: String
    public var width: Int
    public var height: Int
    /// SHA-256 of the decoded pixels, so the same image in PNG and TIFF dedupes.
    public var pixelHash: String
    /// macOS marks every screenshot (⌘⇧4, ⌘⇧3, `screencapture`) with the EXIF user comment
    /// "Screenshot". It's the only reliable sign: the screenshot helper never shows as a running app.
    public var isScreenshot: Bool
}

/// Turns pasteboard or file bytes into something the API accepts, under its size cap.
public enum ImageNormalizer {
    public enum Failure: Error, Equatable {
        case notAnImage
        case cannotFit
        /// More pixels than `maxPixels`: refused from the header, before decoding.
        case tooLarge
    }

    public static let maxUploadBytes = 26_214_400
    /// Decoding needs 4 bytes a pixel, so a small file declaring a huge canvas could exhaust memory.
    /// 100 MP leaves room for the stitcher's 50 MP scrolling captures.
    public static let maxPixels = 100_000_000

    /// PNG and JPEG under the cap pass through unchanged. Other formats become PNG.
    /// Anything over the cap becomes JPEG at 0.9, then shrinks by 0.75 steps until it fits.
    public static func normalize(_ data: Data, maxBytes: Int = maxUploadBytes, maxPixels: Int = maxPixels) throws -> NormalizedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else { throw Failure.notAnImage }
        let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let w = header?[kCGImagePropertyPixelWidth] as? Int, let h = header?[kCGImagePropertyPixelHeight] as? Int,
           w.multipliedReportingOverflow(by: h).overflow || w * h > maxPixels {
            throw Failure.tooLarge
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.notAnImage }
        guard image.width * image.height <= maxPixels else { throw Failure.tooLarge }
        guard let hash = pixelHash(image) else { throw Failure.notAnImage }
        let exif = header?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let isScreenshot = (exif?[kCGImagePropertyExifUserComment] as? String) == "Screenshot"
        let type = CGImageSourceGetType(source).flatMap { UTType($0 as String) }

        func result(_ bytes: Data, _ t: UTType, _ img: CGImage) -> NormalizedImage {
            NormalizedImage(data: bytes, mime: t.preferredMIMEType ?? "application/octet-stream",
                            ext: t == .jpeg ? "jpg" : (t.preferredFilenameExtension ?? "bin"),
                            width: img.width, height: img.height, pixelHash: hash, isScreenshot: isScreenshot)
        }

        if let type, type == .png || type == .jpeg, data.count <= maxBytes {
            return result(data, type, image)
        }
        if type != .png, type != .jpeg, let png = encode(image, as: .png), png.count <= maxBytes {
            return result(png, .png, image)
        }
        var current = image
        for _ in 0..<12 {
            if let jpeg = encode(current, as: .jpeg, quality: 0.9), jpeg.count <= maxBytes {
                return result(jpeg, .jpeg, current)
            }
            guard let smaller = scaled(current, by: 0.75) else { break }
            current = smaller
        }
        throw Failure.cannotFit
    }

    /// Decodes the first frame, for analysis.
    public static func cgImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// SHA-256 hex of the width, height and RGBA8 sRGB pixels. Nil if the pixels can't be drawn:
    /// hashing an undrawn (all-zero) buffer would make every image of that size "the same".
    public static func pixelHash(_ image: CGImage) -> String? {
        let width = image.width, height = image.height, rowBytes = width * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: rowBytes, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var hasher = SHA256()
        hasher.update(data: Data("\(width)x\(height):".utf8))
        hasher.update(data: pixels)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// A JPEG (quality 0.8) whose long edge is `maxEdge` pixels.
    public static func thumbnail(_ data: Data, maxEdge: Int = 240) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(thumb, as: .jpeg, quality: 0.8)
    }

    static func encode(_ image: CGImage, as type: UTType, quality: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [:]
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    private static func scaled(_ image: CGImage, by factor: Double) -> CGImage? {
        let width = max(1, Int(Double(image.width) * factor)), height = max(1, Int(Double(image.height) * factor))
        guard width < image.width,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
