import AppKit
import Observation
import SwiftUI

/// What the panel shows, fed from the stitcher as frames arrive.
@MainActor
@Observable
final class ScrollingState {
    /// Pixels stitched so far.
    var height = 0
    var hasGap = false
    /// The gap is at the top (the last move was upward).
    var gapAtTop = false
    var reachedLimit = false
    /// The content has moved at least once.
    var moved = false
    /// The whole stitched image so far, shrunk.
    var preview: CGImage?
    var finishing = false
}

/// The small panel beside the area: the image so far, its height, Done and Cancel.
/// It never activates the app, so the app being scrolled keeps the keyboard; Return works
/// once the panel itself is clicked.
struct ScrollingPanelView: View {
    let state: ScrollingState
    let scale: CGFloat
    /// Tall enough to show a long capture usefully: about the area's height.
    let previewHeight: CGFloat
    let onDone: () -> Void
    let onCancel: () -> Void

    static let limitMessage = "Reached the longest capture SampleImages can upload: click Done to upload it"

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Scrolling capture").font(DesignTokens.title)
                Spacer()
                if state.height > 0 {
                    Text("\(state.height.formatted()) px tall").font(DesignTokens.meta).foregroundStyle(.secondary).monospacedDigit()
                }
            }

            preview

            // Always the same height, so the panel never resizes away from the area's top.
            Text(note?.text ?? " ")
                .font(DesignTokens.body)
                .foregroundStyle(note?.problem == true ? DesignTokens.problem : .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: DesignTokens.scrollingNoteHeight, alignment: .topLeading)

            HStack {
                Button("Cancel", action: onCancel)
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(state.finishing)
            }
            .controlSize(.regular)
        }
        .padding(DesignTokens.space14)
        .frame(width: DesignTokens.scrollingPanelWidth)
        .background(.regularMaterial, in: .rect(cornerRadius: DesignTokens.radiusCard))
        .tint(DesignTokens.accent)
    }

    private var note: (text: String, problem: Bool)? {
        if state.finishing { return ("Finishing…", false) }
        if state.reachedLimit { return (Self.limitMessage, false) }
        if state.hasGap { return ("Scrolled too far: scroll back to where the preview ends", true) }
        if !state.moved { return ("Scroll the area to capture more", false) }
        return nil
    }

    private var preview: some View {
        ZStack(alignment: state.gapAtTop ? .top : .bottom) {
            RoundedRectangle(cornerRadius: DesignTokens.radiusControl).fill(DesignTokens.control)
            if let image = state.preview {
                // The whole image, shrunk to fit: it gets narrower as it gets taller.
                Image(decorative: image, scale: scale)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if state.hasGap {
                // Where the next part should join: the user scrolls back until this clears.
                Rectangle()
                    .stroke(DesignTokens.problem, style: StrokeStyle(lineWidth: DesignTokens.scrollingBorder,
                                                                      dash: [DesignTokens.space4, DesignTokens.space4]))
                    .frame(height: DesignTokens.scrollingBorder)
            }
        }
        .frame(height: previewHeight)
        .clipShape(.rect(cornerRadius: DesignTokens.radiusControl))
    }
}
