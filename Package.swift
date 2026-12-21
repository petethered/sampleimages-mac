// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Capture",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Updates. The one third-party dependency: a framework copied into Contents/Frameworks
        // by bin/build.sh (SwiftPM resource bundles, the reason for the no-dependency rule, aren't involved).
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
    ],
    targets: [
        // The app's logic, with no UI framework (bin/check.sh enforces it).
        .target(name: "CaptureCore"),
        // The AppKit and Carbon adapters: pasteboard, global hotkeys, drops.
        .target(name: "CapturePlatform", dependencies: ["CaptureCore"]),
        .executableTarget(name: "Capture", dependencies: ["CaptureCore", "CapturePlatform", .product(name: "Sparkle", package: "Sparkle")]),
        // Fakes and fixtures shared by the test targets. Never shipped.
        .target(name: "CaptureTestSupport", dependencies: ["CaptureCore"], path: "Tests/CaptureTestSupport"),
        .testTarget(name: "CaptureCoreTests", dependencies: ["CaptureCore", "CaptureTestSupport"]),
        .testTarget(name: "CapturePlatformTests", dependencies: ["CapturePlatform", "CaptureTestSupport"]),
        .testTarget(name: "CaptureTests", dependencies: ["Capture", "CaptureTestSupport"]),
    ],
    swiftLanguageModes: [.v6]
)
