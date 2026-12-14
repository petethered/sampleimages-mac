import Foundation

/// The Mac's screenshot settings, as far as the folder watcher cares.
public struct ScreenshotSettings: Equatable, Sendable {
    /// Where screenshots that save to a file land.
    public var location: URL
    /// `com.apple.screencapture target`: "file", "clipboard", "preview"… or nil (default: file).
    public var target: String?
    /// Whether any shortcut that saves a file is on: ⌘⇧3 (28), ⌘⇧4 (30) or the ⌘⇧5 panel (184).
    public var saveShortcutsEnabled: Bool

    static let saveShortcutIDs = ["28", "30", "184"]

    /// `symbolicHotkeys` is the `AppleSymbolicHotKeys` dictionary. A shortcut missing from it
    /// is at its default, which is enabled.
    public static func read(screencapture: [String: Any], symbolicHotkeys: [String: Any], home: URL) -> ScreenshotSettings {
        var location = home.appending(path: "Desktop")
        if let raw = screencapture["location"] as? String, !raw.isEmpty {
            if raw == "~" {
                location = home
            } else if raw.hasPrefix("~/") {
                location = home.appending(path: String(raw.dropFirst(2)))
            } else {
                location = URL(fileURLWithPath: raw)
            }
        }
        let enabled = saveShortcutIDs.contains { id in
            guard let entry = symbolicHotkeys[id] as? [String: Any] else { return true }
            return (entry["enabled"] as? Bool) ?? ((entry["enabled"] as? Int).map { $0 != 0 } ?? true)
        }
        return ScreenshotSettings(location: location.standardizedFileURL, target: screencapture["target"] as? String,
                                  saveShortcutsEnabled: enabled)
    }

    /// Reads this Mac's current settings.
    public static func current() -> ScreenshotSettings {
        var screencapture: [String: Any] = [:]
        for key in ["location", "target"] {
            if let v = CFPreferencesCopyAppValue(key as CFString, "com.apple.screencapture" as CFString) { screencapture[key] = v }
        }
        let hotkeys = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString)
            as? [String: Any] ?? [:]
        return read(screencapture: screencapture, symbolicHotkeys: hotkeys, home: FileManager.default.homeDirectoryForCurrentUser)
    }
}

/// Whether the folder watcher should run. Auto watches unless screenshots go to the
/// clipboard or every save-to-file shortcut is off.
public func shouldWatch(_ mode: FolderWatchMode, _ s: ScreenshotSettings) -> Bool {
    switch mode {
    case .on: true
    case .off: false
    case .auto: s.target != "clipboard" && s.saveShortcutsEnabled
    }
}
