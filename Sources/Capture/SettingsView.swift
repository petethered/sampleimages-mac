import CaptureCore
import SwiftUI

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            AccountPane(model: model).tabItem { Label("Account", systemImage: "person.crop.circle") }
            CapturePane(model: model).tabItem { Label("Capture", systemImage: "camera.viewfinder") }
            ShortcutPane(model: model).tabItem { Label("Shortcut", systemImage: "keyboard") }
            GeneralPane(model: model).tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 480)
        .padding(20)
        .tint(DesignTokens.accent)
    }
}

private struct AccountPane: View {
    let model: AppModel
    @State private var email = ""
    @State private var password = ""
    @State private var deviceName = ""

    var body: some View {
        Form {
            if let account = model.account {
                LabeledContent("Signed in as", value: account.email.isEmpty ? "(offline)" : account.email)
                LabeledContent("Email", value: account.verified ? "Verified" : "Not verified yet: check your inbox")
                Button("Sign out") { model.signOut() }
                Text("Signing out removes this Mac's sign-in from the Keychain. To revoke it on the server too, remove this device in the web app's settings.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                TextField("Email", text: $email).textContentType(.username)
                SecureField("Password", text: $password).textContentType(.password)
                TextField("Device name", text: $deviceName)
                if let error = model.signInError {
                    Text(error).foregroundStyle(.red).font(.callout)
                }
                Button(model.signingIn ? "Signing in…" : "Sign in") {
                    Task {
                        await model.signIn(email: email, password: password, deviceName: deviceName)
                        if model.account != nil { password = "" }
                    }
                }
                .disabled(model.signingIn || email.isEmpty || password.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { if deviceName.isEmpty { deviceName = model.deviceName } }
    }
}

private struct CapturePane: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    init(model: AppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        Form {
            Toggle("Pause capture", isOn: $settings.paused)
            Picker("Watch screenshot folder", selection: Binding(get: { settings.folderWatch }, set: { model.setFolderWatch($0) })) {
                Text("Auto").tag(FolderWatchMode.auto)
                Text("On").tag(FolderWatchMode.on)
                Text("Off").tag(FolderWatchMode.off)
            }
            Text("\(model.screenshotSettings.location.path) · \(model.folderWatching ? "watching" : "not watching")")
                .font(.caption).foregroundStyle(.secondary)
            Section("Never capture from these apps") {
                List {
                    ForEach(settings.excludedBundleIDs, id: \.self) { id in
                        HStack {
                            Text(model.appName(id)).help(id)
                            Spacer()
                            Button("Remove") { settings.excludedBundleIDs.removeAll { $0 == id } }.buttonStyle(.link)
                        }
                    }
                }
                .frame(height: 120)
                Button("Add app…") { addApp() }
            }
        }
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

private struct ShortcutPane: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    init(model: AppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        Form {
            LabeledContent("Capture shortcut") {
                ShortcutRecorder(current: settings.hotkey, onStart: { model.pauseHotkey() }) { combo in
                    if combo == settings.hotkey { model.resumeHotkey() } else { model.setHotkey(combo) }
                }
            }
            if let message = model.shortcutMessage {
                Text(message).foregroundStyle(.red).font(.callout)
            }
            Picker("\(settings.hotkey?.display ?? "The shortcut") copies", selection: $settings.controlShift4Copies) {
                Text("URL").tag(CopyKind.defaultLink)
                Text("Share URL").tag(CopyKind.shareLink)
                Text("AI paste block").tag(CopyKind.aiPaste)
            }
            Text("Shows the same crosshair as ⌘⇧4. The URL is copied once the upload finishes.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct GeneralPane: View {
    let model: AppModel
    @State private var launchAtLogin = false

    var body: some View {
        Form {
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in model.launchAtLogin = on }
            Text("Captures and settings live in ~/Library/Application Support/Capture.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { launchAtLogin = model.launchAtLogin }
    }
}
