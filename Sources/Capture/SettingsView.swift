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
        // cross-fades two panes while the window resizes (Pete saw it draw and slide).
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
private struct SettingsTabBar: View {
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

// MARK: - Building blocks

/// Right-aligned labels in a fixed column, the macOS settings layout.
private struct SettingsGrid<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: DesignTokens.space12, verticalSpacing: DesignTokens.space14) {
            content
        }
    }
}

private struct SettingsRow<Content: View>: View {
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

private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(DesignTokens.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Account

private struct AccountPane: View {
    let model: AppModel
    @State private var email = ""
    @State private var password = ""
    @State private var deviceName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space14) {
            if let account = model.account {
                AccountHeader(email: account.email.isEmpty ? "Signed in (offline)" : account.email,
                              status: status(account), statusColor: account.verified ? DesignTokens.ok : DesignTokens.busy,
                              initial: account.email.first.map { String($0).uppercased() })
                SettingsGrid {
                    SettingsRow(label: "This Mac") { Text(model.deviceName) }
                    SettingsRow(label: "Live updates") {
                        Hint(model.liveUpdatesOn
                             ? "On: captures from your other devices appear in the menu as they're made."
                             : "Off: they'll appear when SampleImages next connects.")
                    }
                    SettingsRow(label: "") {
                        Button("Sign out") { model.signOut() }
                        Hint("Removes this Mac's sign-in from the Keychain. To remove it from your account too, sign it out on the web under Settings → Devices.")
                    }
                }
            } else {
                AccountHeader(email: "Not signed in", status: "Sign in to upload your captures and get their links.",
                              statusColor: .secondary, initial: nil)
                SettingsGrid {
                    SettingsRow(label: "Email") {
                        TextField("", text: $email, prompt: Text("you@example.com")).textContentType(.username)
                    }
                    SettingsRow(label: "Password") {
                        SecureField("", text: $password).textContentType(.password)
                    }
                    SettingsRow(label: "This Mac") {
                        TextField("", text: $deviceName)
                        Hint("How this Mac appears in your devices on the web.")
                    }
                    SettingsRow(label: "") {
                        if let error = model.signInError {
                            Text(error).foregroundStyle(DesignTokens.problem).font(DesignTokens.meta)
                        }
                        Button(model.signingIn ? "Signing in…" : "Sign in") {
                            Task {
                                await model.signIn(email: email, password: password, deviceName: deviceName)
                                if model.account != nil { password = "" }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.signingIn || email.isEmpty || password.isEmpty)
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .onAppear { if deviceName.isEmpty { deviceName = model.deviceName } }
    }

    private func status(_ account: AppModel.Account) -> String {
        let email = account.verified ? "Verified" : "Not verified yet: check your inbox"
        return model.liveUpdatesOn ? "\(email) · live updates on" : email
    }
}

/// The account at a glance: an initial in the accent colour and the account's state.
private struct AccountHeader: View {
    let email: String
    let status: String
    let statusColor: Color
    let initial: String?

    var body: some View {
        HStack(spacing: DesignTokens.space14) {
            ZStack {
                Circle().fill(initial == nil ? AnyShapeStyle(DesignTokens.control) : AnyShapeStyle(DesignTokens.accent))
                if let initial {
                    Text(initial).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
                } else {
                    Image(systemName: "person.fill").font(.system(size: 18)).foregroundStyle(.secondary)
                }
            }
            .frame(width: DesignTokens.avatar, height: DesignTokens.avatar)
            VStack(alignment: .leading, spacing: 3) {
                Text(email).font(DesignTokens.settingsHeader).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 5) {
                    if initial != nil { Circle().fill(statusColor).frame(width: 6, height: 6) }
                    Text(status).font(DesignTokens.meta).foregroundStyle(statusColor)
                }
            }
        }
        .padding(.leading, DesignTokens.settingsLabelWidth - DesignTokens.avatar)
        .padding(.bottom, DesignTokens.space4)
    }
}

// MARK: - Capture

private struct CapturePane: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    init(model: AppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        SettingsGrid {
            SettingsRow(label: "Capture") {
                Toggle("Screenshots and copied images", isOn: Binding(get: { !settings.paused }, set: { settings.paused = !$0 }))
            }
            SettingsRow(label: "Screenshot folder") {
                Picker("", selection: Binding(get: { settings.folderWatch }, set: { model.setFolderWatch($0) })) {
                    Text("Auto").tag(FolderWatchMode.auto)
                    Text("On").tag(FolderWatchMode.on)
                    Text("Off").tag(FolderWatchMode.off)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Hint("\(abbreviate(model.screenshotSettings.location.path)) · \(model.folderWatching ? "watching" : "not watching")")
            }
            SettingsRow(label: "Never capture from") {
                ExcludedApps(settings: settings, model: model)
            }
        }
    }

    private func abbreviate(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

private struct ExcludedApps: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space8) {
            if settings.excludedBundleIDs.isEmpty {
                Hint("No apps. Password managers are always skipped.")
            } else {
                VStack(spacing: 0) {
                    ForEach(settings.excludedBundleIDs, id: \.self) { id in
                        HStack(spacing: DesignTokens.space8) {
                            AppIcon(bundleID: id)
                            if isInstalled(id) {
                                Text(model.appName(id)).help(id)
                            } else {
                                Text(id).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                Text("not installed").font(DesignTokens.meta).foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Button { settings.excludedBundleIDs.removeAll { $0 == id } } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove \(model.appName(id))")
                        }
                        .padding(.horizontal, DesignTokens.space10)
                        .padding(.vertical, DesignTokens.space6)
                        if id != settings.excludedBundleIDs.last {
                            Rectangle().fill(DesignTokens.hairline).frame(height: 0.5).padding(.leading, 36)
                        }
                    }
                }
                .background(.background, in: RoundedRectangle(cornerRadius: DesignTokens.radiusControl))
                .overlay(RoundedRectangle(cornerRadius: DesignTokens.radiusControl).strokeBorder(DesignTokens.hairline))
            }
            Button("Add app…") { addApp() }
        }
    }

    private func isInstalled(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier,
              !settings.excludedBundleIDs.contains(id) else { return }
        settings.excludedBundleIDs.append(id)
    }
}

private struct AppIcon: View {
    let bundleID: String
    var body: some View {
        Group {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
            } else {
                Image(systemName: "app.dashed").foregroundStyle(.secondary)
            }
        }
        .frame(width: 18, height: 18)
    }
}

// MARK: - Shortcut

private struct ShortcutPane: View {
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

// MARK: - General

private struct GeneralPane: View {
    let model: AppModel
    @State private var launchAtLogin = false
    @State private var automaticallyChecks = true

    var body: some View {
        SettingsGrid {
            SettingsRow(label: "Startup") {
                Toggle("Open SampleImages at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in model.launchAtLogin = on }
            }
            SettingsRow(label: "Updates") {
                Toggle("Check for updates automatically", isOn: $automaticallyChecks)
                    .onChange(of: automaticallyChecks) { _, on in model.updater.automaticallyChecks = on }
                Button("Check now…") { model.updater.checkForUpdates() }
                Hint("You're on SampleImages \(model.updater.currentVersion).")
            }
            SettingsRow(label: "Your captures") {
                Text("~/Library/Application Support/Capture").textSelection(.enabled)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([LocalStore.defaultRoot])
                }
                Hint("The newest 50 are kept on this Mac; everything is on the web.")
            }
        }
        .onAppear {
            launchAtLogin = model.launchAtLogin
            automaticallyChecks = model.updater.automaticallyChecks
        }
    }
}
