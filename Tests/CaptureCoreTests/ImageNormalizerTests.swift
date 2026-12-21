import Foundation
import Testing
import UniformTypeIdentifiers
@testable import CaptureCore
import CaptureTestSupport

struct ImageNormalizerTests {
    @Test func pngPassesThroughUnchanged() throws {
        let png = Fixtures.encode(Fixtures.blocks(), as: .png)
        let n = try ImageNormalizer.normalize(png)
        #expect(n.data == png)
        #expect(n.mime == "image/png")
        #expect(n.ext == "png")
        #expect(n.width == 320 && n.height == 200)
    }

    @Test func jpegPassesThroughUnchanged() throws {
        let jpeg = Fixtures.encode(Fixtures.blocks(), as: .jpeg, quality: 0.8)
        let n = try ImageNormalizer.normalize(jpeg)
        #expect(n.data == jpeg)
        #expect(n.mime == "image/jpeg")
        #expect(n.ext == "jpg")
    }

    @Test func tiffBecomesPNG() throws {
        let n = try ImageNormalizer.normalize(Fixtures.encode(Fixtures.blocks(), as: .tiff))
        #expect(n.mime == "image/png")
        #expect(n.ext == "png")
        #expect(UTType(filenameExtension: "png") != nil)
        #expect(n.data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func samePixelsSameHashAcrossFormats() throws {
        let image = Fixtures.blocks(seed: 3)
        let fromPNG = try ImageNormalizer.normalize(Fixtures.encode(image, as: .png))
        let fromTIFF = try ImageNormalizer.normalize(Fixtures.encode(image, as: .tiff))
        #expect(fromPNG.pixelHash == fromTIFF.pixelHash)
        #expect(fromPNG.pixelHash.count == 64)
    }

    @Test func differentPixelsDifferentHash() {
        #expect(ImageNormalizer.pixelHash(Fixtures.blocks(seed: 1)) != ImageNormalizer.pixelHash(Fixtures.blocks(seed: 2)))
    }

    @Test func oversizeFitsUnderCap() throws {
        let png = Fixtures.encode(Fixtures.noise(width: 6016, height: 3384), as: .png)
        #expect(png.count > 2_000_000)
        let n = try ImageNormalizer.normalize(png, maxBytes: 2_000_000)
        #expect(n.data.count <= 2_000_000)
        #expect(n.mime == "image/jpeg")
        #expect(n.ext == "jpg")
        let size = try #require(Fixtures.size(of: n.data))
        #expect(size.width == n.width && size.height == n.height)
    }

    @Test func tooManyPixelsRefusedBeforeDecoding() {
        // 320×200 = 64,000 pixels, over a 10,000-pixel budget: refused from the header alone.
        let png = Fixtures.encode(Fixtures.blocks(), as: .png)
        #expect(throws: ImageNormalizer.Failure.tooLarge) { try ImageNormalizer.normalize(png, maxPixels: 10_000) }
    }

    @Test func pixelBudgetCoversAScrollingCapture() throws {
        // The stitcher's own cap is 50 MP; anything it makes must still upload.
        #expect(ImageNormalizer.maxPixels >= 50_000_000)
    }

    @Test func garbageThrows() {
        #expect(throws: ImageNormalizer.Failure.notAnImage) { try ImageNormalizer.normalize(Data("hello".utf8)) }
    }

    @Test func thumbnailLongEdgeIs240() throws {
        let png = Fixtures.encode(Fixtures.blocks(width: 1200, height: 600), as: .png)
        let thumb = try #require(ImageNormalizer.thumbnail(png))
        let size = try #require(Fixtures.size(of: thumb))
        #expect(size.width == 240 && size.height == 120)
        #expect(thumb.starts(with: [0xFF, 0xD8]))
    }

    @Test func decodesForAnalysis() throws {
        let image = try #require(ImageNormalizer.cgImage(Fixtures.encode(Fixtures.blocks(), as: .png)))
        #expect(image.width == 320)
        #expect(ImageNormalizer.cgImage(Data("nope".utf8)) == nil)
    }

    @Test func macOSScreenshotMarkerDetected() throws {
        let shot = Fixtures.encode(Fixtures.blocks(), as: .png, userComment: "Screenshot")
        #expect(try ImageNormalizer.normalize(shot).isScreenshot)
        #expect(try !ImageNormalizer.normalize(Fixtures.encode(Fixtures.blocks(), as: .png)).isScreenshot)
        #expect(try !ImageNormalizer.normalize(Fixtures.encode(Fixtures.blocks(), as: .png, userComment: "Holiday")).isScreenshot)
    }

    @Test func markerSurvivesTIFFConversion() throws {
        let shot = Fixtures.encode(Fixtures.blocks(), as: .tiff, userComment: "Screenshot")
        #expect(try ImageNormalizer.normalize(shot).isScreenshot)
    }
}
