import AppKit
import CaptureCore
import SwiftUI

struct CapturePane: View {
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

struct ExcludedApps: View {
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

struct AppIcon: View {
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
