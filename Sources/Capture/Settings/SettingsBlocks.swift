import AppKit
import CaptureCore
import SwiftUI

/// Right-aligned labels in a fixed column, the macOS settings layout.
struct SettingsGrid<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: DesignTokens.space12, verticalSpacing: DesignTokens.space14) {
            content
        }
    }
}

struct SettingsRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content
    var body: some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: DesignTokens.settingsLabelWidth, alignment: .trailing)
            VStack(alignment: .leading, spacing: DesignTokens.space4) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(DesignTokens.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
