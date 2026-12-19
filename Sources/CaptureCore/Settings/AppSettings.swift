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
        static let scrollingHotkey = "scrollingHotkey"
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
        // An empty value means "turned off", so it doesn't fall back to the default.
        didSet { store(hotkey, forKey: Key.hotkey) }
    }

    /// The scrolling capture shortcut; nil when the user turned it off.
    public var scrollingHotkey: KeyCombo? {
        didSet { store(scrollingHotkey, forKey: Key.scrollingHotkey) }
    }

    /// A development override carries the password and device token, so it must be https, or
    /// plain http only to this Mac itself.
    static func acceptedAPIBase(_ url: URL) -> URL? {
        switch url.scheme?.lowercased() {
        case "https": return url.host() == nil ? nil : url
        case "http": return ["localhost", "127.0.0.1", "::1"].contains(url.host() ?? "") ? url : nil
        default: return nil
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        apiBase = defaults.string(forKey: Key.apiBase).flatMap(URL.init(string:)).flatMap(Self.acceptedAPIBase) ?? Self.defaultAPIBase
        paused = defaults.bool(forKey: Key.paused)
        controlShift4Copies = defaults.string(forKey: Key.controlShift4Copies).flatMap(CopyKind.init(rawValue:)) ?? .defaultLink
        folderWatch = defaults.string(forKey: Key.folderWatch).flatMap(FolderWatchMode.init(rawValue:)) ?? .auto
        excludedBundleIDs = defaults.stringArray(forKey: Key.excludedBundleIDs) ?? Self.defaultExcludedBundleIDs
        hotkey = Self.storedCombo(defaults, Key.hotkey, default: .controlShift4)
        scrollingHotkey = Self.storedCombo(defaults, Key.scrollingHotkey, default: .controlShiftS)
    }

    private func store(_ combo: KeyCombo?, forKey key: String) {
        defaults.set(combo.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: key)
    }

    /// A stored shortcut: missing means the default, an empty value means turned off.
    private static func storedCombo(_ defaults: UserDefaults, _ key: String, default value: KeyCombo) -> KeyCombo? {
        guard let data = defaults.data(forKey: key) else { return value }
        return try? JSONDecoder().decode(KeyCombo.self, from: data)
    }
}
