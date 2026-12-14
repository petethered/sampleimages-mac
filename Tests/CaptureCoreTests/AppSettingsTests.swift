import Foundation
import Testing
@testable import CaptureCore

@MainActor
struct AppSettingsTests {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "capture-tests-\(UUID().uuidString)")!
    }

    @Test func defaultsAreSpecValues() {
        let s = AppSettings(defaults: freshDefaults())
        #expect(s.apiBase == URL(string: "https://api.sampleimages.com")!)
        #expect(s.webBase == URL(string: "https://capture.sampleimages.com")!)
        #expect(s.paused == false)
        #expect(s.controlShift4Copies == .defaultLink)
        #expect(s.folderWatch == .auto)
        #expect(s.excludedBundleIDs == [
            "com.1password.1password",
            "com.agilebits.onepassword7",
            "com.bitwarden.desktop",
            "com.apple.keychainaccess",
            "com.apple.Passwords",
        ])
    }

    @Test func roundTrips() {
        let defaults = freshDefaults()
        let s = AppSettings(defaults: defaults)
        s.paused = true
        s.controlShift4Copies = .aiPaste
        s.folderWatch = .off
        s.excludedBundleIDs = ["com.example.vault"]

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.paused == true)
        #expect(reloaded.controlShift4Copies == .aiPaste)
        #expect(reloaded.folderWatch == .off)
        #expect(reloaded.excludedBundleIDs == ["com.example.vault"])
    }

    @Test func apiBaseOverride() {
        let defaults = freshDefaults()
        defaults.set("http://localhost:8011", forKey: "apiBase")
        #expect(AppSettings(defaults: defaults).apiBase == URL(string: "http://localhost:8011")!)
    }
}
