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
        .target(name: "CaptureCore"),
        .executableTarget(name: "Capture", dependencies: ["CaptureCore", .product(name: "Sparkle", package: "Sparkle")]),
        .testTarget(name: "CaptureCoreTests", dependencies: ["CaptureCore"]),
    ],
    swiftLanguageModes: [.v6]
)
