import AppKit
import CaptureCore
import SwiftUI

struct GeneralPane: View {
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
