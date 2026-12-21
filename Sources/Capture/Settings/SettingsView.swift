import AppKit
import CaptureCore
import SwiftUI

/// The settings window (direction S3, "Refined tabs"): a tab bar of icon buttons, then one
/// pane of right-aligned labels and native controls, in the menu's tokens.
struct SettingsView: View {
    let model: AppModel
    @AppStorage("settingsTab") private var tab: SettingsTab = .account

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabBar(selection: $tab)
            Group {
                switch tab {
                case .account: AccountPane(model: model)
                case .capture: CapturePane(model: model)
                case .shortcut: ShortcutPane(model: model)
                case .general: GeneralPane(model: model)
                }
            }
            .font(DesignTokens.settingsBody)
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 24)
            // One height for every pane: a window that resized per tab kept its bottom edge,
            // so the title and tab bar jumped and the cursor landed on another tab.
            .frame(width: DesignTokens.settingsWidth, alignment: .top)
            .frame(minHeight: DesignTokens.settingsPaneHeight, alignment: .top)
        }
        .tint(DesignTokens.accent)
        .navigationTitle(tab.title)
        // No animation on switching tabs: the panes differ in height, so an animated switch
        // cross-fades two panes while the window resizes (it visibly drew and slid).
        // Native settings windows switch instantly.
        .transaction { $0.animation = nil }
    }
}

enum SettingsTab: String, CaseIterable {
    case account, capture, shortcut, general

    var title: String {
        switch self {
        case .account: "Account"
        case .capture: "Capture"
        case .shortcut: "Shortcut"
        case .general: "General"
        }
    }

    var symbol: String {
        switch self {
        case .account: "person.crop.circle"
        case .capture: "camera.viewfinder"
        case .shortcut: "keyboard"
        case .general: "gearshape"
        }
    }
}

/// Icon-over-label tabs, like a native preferences toolbar; the selected one takes the accent.
struct SettingsTabBar: View {
    @Binding var selection: SettingsTab

    var body: some View {
        HStack(spacing: DesignTokens.space4) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                TabButton(tab: tab, selected: tab == selection) { selection = tab }
            }
        }
        .padding(.vertical, DesignTokens.space6)
        .frame(maxWidth: .infinity)
        .background(DesignTokens.control.opacity(0.5))
        .overlay(alignment: .bottom) { Rectangle().fill(DesignTokens.hairline).frame(height: 0.5) }
    }

    private struct TabButton: View {
        let tab: SettingsTab
        let selected: Bool
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                VStack(spacing: 3) {
                    Image(systemName: tab.symbol).font(.system(size: 19)).frame(height: 22)
                    Text(tab.title).font(DesignTokens.meta)
                }
                .frame(width: DesignTokens.settingsTab.width, height: DesignTokens.settingsTab.height)
                .foregroundStyle(selected ? DesignTokens.accent : Color.secondary)
                .background(selected || hovering ? DesignTokens.control : .clear,
                            in: RoundedRectangle(cornerRadius: DesignTokens.radiusControl))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
