import CoreGraphics
import Foundation

/// The stitched image, whole (`pngData`) or shrunk for the panel (`preview`).
extension Stitcher {
    /// The whole stitched image. Frames from ScreenCaptureKit are BGRA.
    func image() -> CGImage? {
        // One copy into Data: the image can be 200 MB.
        var data = Data(capacity: height * rowBytes)
        if let first {
            data.append(contentsOf: first.pixels)
        } else {
            data.append(contentsOf: headerPixels)
            for block in above.reversed() { data.append(contentsOf: block) }
            data.append(contentsOf: below)
            data.append(contentsOf: footerPixels)
        }
        return Self.makeImage(data, width: width, height: height)
    }

    /// The whole stitched image as PNG, ready for `CaptureEngine.ingest` (which turns an
    /// over-25 MB PNG into JPEG).
    public func pngData() -> Data? {
        image().flatMap { ImageNormalizer.encode($0, as: .png) }
    }

    /// The whole image so far, shrunk by a whole factor to at most `maxWidth` pixels wide. Kept up
    /// to date as rows are added, so it costs little however tall the image is.
    public func preview(maxWidth: Int) -> CGImage? {
        if maxWidth != previewWidth {
            previewWidth = maxWidth
            if first == nil { rebuildPreview() }
        }
        let shrink = PreviewStrip.factor(width: width, maxWidth: maxWidth)
        let outWidth = width / shrink
        if let first {
            let small = PreviewStrip.shrink(first.pixels, width: width, rows: frameHeight, by: shrink)
            return Self.makeImage(Data(small), width: outWidth, height: small.count / (outWidth * 4))
        }
        let top = PreviewStrip.shrink(headerPixels, width: width, rows: headerPixels.count / rowBytes, by: shrink)
        let bottom = PreviewStrip.shrink(footerPixels, width: width, rows: footerPixels.count / rowBytes, by: shrink)
        let all = top + preview.pixels + bottom
        return Self.makeImage(Data(all), width: outWidth, height: all.count / max(outWidth * 4, 1))
    }

    func rebuildPreview() {
        preview.reset(width: width, maxWidth: previewWidth)
        for block in above.reversed() { preview.addBelow(block, rowBytes: rowBytes) }
        preview.addBelow(below, rowBytes: rowBytes)
    }

    /// BGRA with the alpha byte ignored (screen frames are opaque), so the PNG has no alpha channel.
    static let bgra = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)

    static func makeImage(_ data: Data, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bgra, provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
