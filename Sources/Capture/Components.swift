import CaptureCore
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
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: done ? "checkmark" : symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(done ? DesignTokens.accent : .primary)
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

    var body: some View {
        Button(action: action) {
            ZStack {
                if let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Color.secondary.opacity(0.15)
                }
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
