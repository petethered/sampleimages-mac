import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import CaptureCore
import CaptureTestSupport

/// Stitches real screenshots of a scrolled page, for tuning the matcher on real text rendering.
/// Off unless STITCH_FRAMES_DIR names a folder of PNG frames (sorted by name, all one size);
/// it writes stitched.png there and expects the height in STITCH_EXPECT_HEIGHT, if given. No frame
/// may be lost (STITCH_ALLOW_LOST=1 allows a capture that really was scrolled too far).
/// Its prints are its report, read by whoever is tuning: the time per frame, the outcome counts,
/// and with STITCH_TRACE each frame's outcome. A normal `swift test` skips it, so they never show.
struct StitcherRealFramesTests {
    static let dir = ProcessInfo.processInfo.environment["STITCH_FRAMES_DIR"]

    @Test(.enabled(if: dir != nil)) func stitchesRealFrames() throws {
        let folder = URL(fileURLWithPath: try #require(Self.dir))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" && $0.lastPathComponent != "stitched.png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var stitcher: Stitcher?
        var lost: [String] = []
        var counts: [String: Int] = [:]
        var times: [Double] = []
        for file in files {
            let frame = try #require(Self.bgra(file))
            let s = stitcher ?? Stitcher(width: frame.width, height: frame.height)
            stitcher = s
            let clock = ContinuousClock.now
            let outcome = s.add(frame)
            let spent = ContinuousClock.now - clock
            times.append(Double(spent.components.attoseconds) / 1e15 + Double(spent.components.seconds) * 1000)
            let kind = "\(outcome)".components(separatedBy: "(")[0]
            counts[kind, default: 0] += 1
            if outcome == .lost { lost.append(file.lastPathComponent) }
            if files.count <= 60 || ProcessInfo.processInfo.environment["STITCH_TRACE"] != nil {
                print("TRACE \(file.lastPathComponent): \(outcome) → \(s.height) px at \(s.position)")
            }
        }
        let s = try #require(stitcher)
        // As the app does when the capture finishes.
        if s.settle() == .lost { lost.append("settle") }
        let sorted = times.sorted()
        if !sorted.isEmpty {
            print(String(format: "TIME per frame: median %.1f ms, 90%% %.1f ms, max %.1f ms", sorted[sorted.count / 2],
                         sorted[sorted.count * 9 / 10], sorted.last!))
        }
        print("frames \(files.count), \(counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")); "
              + "height \(s.height) px; lost at \(lost.prefix(10).joined(separator: " "))")
        #expect(!s.hasGap)
        if ProcessInfo.processInfo.environment["STITCH_ALLOW_LOST"] == nil { #expect(lost.isEmpty) }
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
