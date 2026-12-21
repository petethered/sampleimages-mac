import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Test images drawn in code, so the repo carries no binary fixtures.
public enum Fixtures {
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    public static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// A simple image: a white field with a colored block whose position depends on `seed`.
    public static func blocks(seed: Int = 0, width: Int = 320, height: Int = 200) -> CGImage {
        let ctx = context(width, height)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 10 + seed * 7, y: 20, width: 80, height: 60))
        return ctx.makeImage()!
    }

    /// Black text on white, big enough for Vision to read reliably.
    public static func text(_ string: String, width: Int = 1400, height: Int = 200) -> CGImage {
        let ctx = context(width, height)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Menlo" as CFString, 48, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
        ctx.textPosition = CGPoint(x: 40, y: 80)
        CTLineDraw(line, ctx)
        return ctx.makeImage()!
    }

    /// Black text on white at several heights; each `top` is the text's distance from the image's top edge.
    public static func textAt(_ lines: [(String, top: Int)], width: Int, height: Int) -> CGImage {
        let ctx = context(width, height)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Menlo" as CFString, 48, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        for (string, top) in lines {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
            ctx.textPosition = CGPoint(x: 40, y: height - top - 40)
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage()!
    }

    /// Random pixels: compresses badly, so it's the worst case for the size cap.
    public static func noise(width: Int, height: Int) -> CGImage {
        let ctx = context(width, height)
        let buffer = ctx.data!.bindMemory(to: UInt32.self, capacity: width * height)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in 0..<(width * height) {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            buffer[i] = UInt32(truncatingIfNeeded: state) | 0xFF00_0000
        }
        return ctx.makeImage()!
    }

    /// `userComment` sets the EXIF user comment, which macOS sets to "Screenshot" on screenshots.
    public static func encode(_ image: CGImage, as type: UTType, quality: Double? = nil, userComment: String? = nil) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [:]
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        if let userComment { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: userComment] }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    public static func size(of data: Data) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (w, h)
    }
}
