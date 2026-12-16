import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import CaptureCore

/// Stitches real screenshots of a scrolled page, for tuning the matcher on real text rendering.
/// Off unless STITCH_FRAMES_DIR names a folder of PNG frames (sorted by name, all one size);
/// it writes stitched.png there and expects the height in STITCH_EXPECT_HEIGHT, if given.
struct StitcherRealFramesTests {
    static let dir = ProcessInfo.processInfo.environment["STITCH_FRAMES_DIR"]

    @Test(.enabled(if: dir != nil)) func stitchesRealFrames() throws {
        let folder = URL(fileURLWithPath: try #require(Self.dir))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" && $0.lastPathComponent != "stitched.png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var stitcher: Stitcher?
        for file in files {
            let frame = try #require(Self.bgra(file))
            let s = stitcher ?? Stitcher(width: frame.width, height: frame.height)
            stitcher = s
            print("\(file.lastPathComponent): \(s.add(frame)) → \(s.height) px")
        }
        let s = try #require(stitcher)
        #expect(!s.hasGap)
        try #require(s.pngData()).write(to: folder.appending(path: "stitched.png"))
        if let expected = ProcessInfo.processInfo.environment["STITCH_EXPECT_HEIGHT"].flatMap(Int.init) {
            #expect(s.height == expected)
        }
    }

    static func bgra(_ url: URL) -> StitchFrame? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: Stitcher.bgra.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? StitchFrame(width: w, height: h, pixels: pixels) : nil
    }
}
