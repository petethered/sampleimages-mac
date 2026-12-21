import AppKit
import CaptureCore
import SwiftUI

struct ShortcutPane: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    init(model: AppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        SettingsGrid {
            shortcutRow(.capture, current: settings.hotkey,
                        hint: "Shows the same crosshair as ⌘⇧4, then copies once the upload finishes.")
            shortcutRow(.scrollingCapture, current: settings.scrollingHotkey,
                        hint: "Drag an area, then scroll. Done or Return uploads it and copies the link; Esc cancels.")
            SettingsRow(label: "It copies") {
                Picker("", selection: $settings.controlShift4Copies) {
                    Text("Link").tag(CopyKind.defaultLink)
                    Text("Share link").tag(CopyKind.shareLink)
                    Text("AI paste").tag(CopyKind.aiPaste)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Hint(copyHint)
            }
        }
    }

    private func shortcutRow(_ action: ShortcutAction, current: KeyCombo?, hint: String) -> some View {
        SettingsRow(label: action.label) {
            ShortcutRecorder(current: current, onStart: { model.pauseHotkey(action) }) { combo in
                if combo == current { model.resumeHotkey(action) } else { model.setHotkey(combo, for: action) }
            }
            if let message = model.shortcutMessage(for: action) {
                Text(message).foregroundStyle(DesignTokens.problem).font(DesignTokens.meta)
            }
            Hint(hint)
        }
    }

    private var copyHint: String {
        switch settings.controlShift4Copies {
        case .defaultLink: "Private unless the capture is shared."
        case .shareLink: "Shares the capture, then copies its public link."
        case .aiPaste: "The link plus the text in the image, ready to paste to Claude."
        }
    }
}
