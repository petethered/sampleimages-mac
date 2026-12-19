import CaptureCore
import ImageIO
import SwiftUI

/// Which copy action just ran, so its button can show a check for a moment.
enum CopyTarget: Hashable {
    case aiPaste, url, share, image
}

/// A small icon-only button with a hover wash and a tooltip.
struct IconButton: View {
    let symbol: String
    let label: String
    var done = false
    var size = DesignTokens.iconButton
    var background = Color.clear
    /// The symbol's colour; the delete buttons use DesignTokens.destructive.
    var tint = Color.primary
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: done ? "checkmark" : symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(done ? DesignTokens.accent : tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size.width, height: size.height)
                .background(hovering ? DesignTokens.controlHover : background,
                            in: .rect(cornerRadius: DesignTokens.radiusControl - 1))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The upload state as a short coloured label.
struct StatusText: View {
    let record: CaptureRecord
    let signedIn: Bool

    var body: some View {
        switch record.status {
        case .uploaded:
            Label("Uploaded", systemImage: "checkmark").foregroundStyle(DesignTokens.ok)
        case .queued where !signedIn:
            Label("Waiting for sign-in", systemImage: "pause.circle").foregroundStyle(.secondary)
        case .queued, .uploading:
            Label("Uploading", systemImage: "arrow.up.circle").foregroundStyle(DesignTokens.busy)
        case .held:
            Label("Waiting", systemImage: "pause.circle").foregroundStyle(DesignTokens.busy)
        case .failed:
            Label("Failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(DesignTokens.problem)
        }
    }
}

/// A capture's picture, filling its frame; clicking it copies the image.
struct CaptureImage: View {
    let url: URL
    let copied: Bool
    let action: () -> Void
    /// Decoded off the main actor: a scrolling capture can be 20,000 px tall, and the menu re-renders often.
    @State private var image: NSImage?

    var body: some View {
        Button(action: action) {
            ZStack {
                // The filled image sits in an overlay on a flexible clear view, so it takes the
                // frame it's given: a wide screenshot can't report its scaled width and stretch
                // the latest card past the menu (which centred and clipped it).
                Color.secondary.opacity(0.15)
                    .overlay {
                        if let image {
                            Image(nsImage: image).resizable().scaledToFill()
                        }
                    }
                    .clipped()
                    .task(id: url) { image = await CaptureImageCache.image(at: url) }
                if copied {
                    Text("Copied")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, DesignTokens.space6)
                        .padding(.vertical, DesignTokens.space2)
                        .background(DesignTokens.accent, in: .rect(cornerRadius: 4))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Copy the image")
        .accessibilityLabel("Copy the image")
    }
}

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

/// Runs a copy action and marks it done for 1.2 s.
@MainActor
func flash(_ target: CopyTarget, in binding: Binding<CopyTarget?>, perform: @escaping () async -> Void) {
    Task {
        await perform()
        withAnimation(.snappy) { binding.wrappedValue = target }
        try? await Task.sleep(for: .seconds(1.2))
        withAnimation(.snappy) { if binding.wrappedValue == target { binding.wrappedValue = nil } }
    }
}

extension CaptureRecord {
    /// "App" or "App · “Window”", for the one-line source.
    var sourceLine: (app: String, window: String?) {
        var app = meta.app ?? (kind == .screenshot ? "Screenshot" : "Clipboard")
        if source == .remote { app += " · other device" }
        return (app, meta.window.flatMap { $0.isEmpty ? nil : "“\($0)”" })
    }

    var failureReason: String? {
        switch status {
        case .failed(let m), .held(let m): m
        default: nil
        }
    }
}
