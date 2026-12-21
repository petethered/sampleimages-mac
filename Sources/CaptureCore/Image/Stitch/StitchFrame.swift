import CoreGraphics
import Foundation

/// One frame of the scrolling area: 4 bytes per pixel, rows tightly packed.
public struct StitchFrame: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4, "a frame is width × height × 4 bytes")
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

extension StitchFrame {
    /// The frame as PNG, for the diagnostics switch (BGRA, as ScreenCaptureKit gives it).
    public func pngData() -> Data? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: Stitcher.bgra, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return ImageNormalizer.encode(image, as: .png)
    }
}

/// What one frame did to the stitched image.
public enum StitchOutcome: Equatable, Sendable {
    /// The first frame.
    case started
    /// The image grew by this many rows (new content below, or above when scrolling up).
    case appended(Int)
    /// Nothing moved (or something changed in place, like a blinking caret).
    case unchanged
    /// The frame is held back (half drawn, or not placed yet): the next frame, or `settle`, decides.
    case held
    /// The content moved, but only over what's already captured.
    case alreadyCaptured
    /// The frame doesn't overlap the last one: scrolled further than the area between frames. Said
    /// once it's sure: after `maxHeldInARow` held frames, or at `settle`.
    case lost
    /// The image is as tall as an upload may be; nothing more is added.
    case reachedLimit
}
