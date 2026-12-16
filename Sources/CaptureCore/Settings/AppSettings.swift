import Foundation
import Observation

/// What Control-Shift-4 puts on the clipboard once its upload succeeds.
public enum CopyKind: String, CaseIterable, Sendable {
    case defaultLink, shareLink, aiPaste
}

/// Whether the screenshot folder is watched. `auto` follows the Mac's screenshot settings.
public enum FolderWatchMode: String, CaseIterable, Sendable {
    case auto, on, off
}

/// The app's settings, kept in UserDefaults. Views bind to it directly.
@MainActor
@Observable
public final class AppSettings {
    nonisolated public static let defaultAPIBase = URL(string: "https://api.sampleimages.com")!
    nonisolated public static let defaultWebBase = URL(string: "https://sampleimages.com")!
    nonisolated public static let defaultExcludedBundleIDs = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
    ]

    private enum Key {
        static let apiBase = "apiBase"
        static let paused = "paused"
        static let controlShift4Copies = "controlShift4Copies"
        static let folderWatch = "folderWatch"
        static let excludedBundleIDs = "excludedBundleIDs"
        static let hotkey = "hotkey"
        static let scrollHotkey = "scrollHotkey"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// Only overridable through the `apiBase` default, for development.
    public let apiBase: URL
    public let webBase = AppSettings.defaultWebBase

    public var paused: Bool { didSet { defaults.set(paused, forKey: Key.paused) } }
    public var controlShift4Copies: CopyKind {
        didSet { defaults.set(controlShift4Copies.rawValue, forKey: Key.controlShift4Copies) }
    }
    public var folderWatch: FolderWatchMode {
        didSet { defaults.set(folderWatch.rawValue, forKey: Key.folderWatch) }
    }
    public var excludedBundleIDs: [String] {
        didSet { defaults.set(excludedBundleIDs, forKey: Key.excludedBundleIDs) }
    }
    /// The Control-Shift-4 shortcut; nil when the user turned it off.
    public var hotkey: KeyCombo? {
        didSet {
            // An empty value means "turned off", so it doesn't fall back to the default.
            defaults.set(hotkey.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: Key.hotkey)
        }
    }

    /// The scrolling capture shortcut; nil when the user turned it off.
    public var scrollHotkey: KeyCombo? {
        didSet { defaults.set(scrollHotkey.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: Key.scrollHotkey) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        apiBase = defaults.string(forKey: Key.apiBase).flatMap(URL.init(string:)) ?? Self.defaultAPIBase
        paused = defaults.bool(forKey: Key.paused)
        controlShift4Copies = defaults.string(forKey: Key.controlShift4Copies).flatMap(CopyKind.init(rawValue:)) ?? .defaultLink
        folderWatch = defaults.string(forKey: Key.folderWatch).flatMap(FolderWatchMode.init(rawValue:)) ?? .auto
        excludedBundleIDs = defaults.stringArray(forKey: Key.excludedBundleIDs) ?? Self.defaultExcludedBundleIDs
        if let data = defaults.data(forKey: Key.hotkey) {
            hotkey = try? JSONDecoder().decode(KeyCombo.self, from: data)
        } else {
            hotkey = .controlShift4
        }
        scrollHotkey = Self.combo(defaults, Key.scrollHotkey, default: .controlShiftS)
    }

    /// A stored shortcut: missing means the default, an empty value means turned off.
    private static func combo(_ defaults: UserDefaults, _ key: String, default value: KeyCombo) -> KeyCombo? {
        guard let data = defaults.data(forKey: key) else { return value }
        return try? JSONDecoder().decode(KeyCombo.self, from: data)
    }
}
