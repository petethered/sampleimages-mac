import CaptureCore
import CapturePlatform
import Foundation
import Observation

/// The app's global shortcuts.
enum ShortcutAction: CaseIterable {
    case capture, scrollingCapture

    /// As the Settings row names it.
    var label: String {
        switch self {
        case .capture: "Capture shortcut"
        case .scrollingCapture: "Scrolling capture shortcut"
        }
    }
}

/// Registers the global shortcuts, and changes them from Settings: a combo the system
/// refuses, or that the other shortcut already has, keeps the old one and says why.
@MainActor
@Observable
final class ShortcutController {
    /// Shown in Settings next to each shortcut recorder.
    private(set) var messages: [ShortcutAction: String] = [:]
    /// Shown in the menu when a saved shortcut couldn't be registered at launch.
    private(set) var unavailable: String?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var hotkeys: [ShortcutAction: GlobalHotkeyRegistering] = [:]

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// Makes one hotkey per action; each runs its action when pressed.
    func install(_ makeHotkey: (@escaping () -> Void) -> GlobalHotkeyRegistering, actions: [ShortcutAction: () -> Void]) {
        for (action, run) in actions { hotkeys[action] = makeHotkey(run) }
    }

    /// Registers the saved combos (at launch); a refused one is reported in the menu.
    func registerSaved() {
        for action in ShortcutAction.allCases {
            if let combo = combo(for: action), hotkeys[action]?.register(combo) != true {
                unavailable = unavailable ?? Self.takenMessage(combo)
            }
        }
    }

    func combo(for action: ShortcutAction) -> KeyCombo? {
        switch action {
        case .capture: settings.hotkey
        case .scrollingCapture: settings.scrollingHotkey
        }
    }

    private func store(_ combo: KeyCombo?, for action: ShortcutAction) {
        switch action {
        case .capture: settings.hotkey = combo
        case .scrollingCapture: settings.scrollingHotkey = combo
        }
    }

    /// Applies a new shortcut; keeps the old one if the system refuses it or the other shortcut has it.
    func set(_ combo: KeyCombo?, for action: ShortcutAction) {
        guard let hotkey = hotkeys[action] else { return }
        let old = self.combo(for: action)
        guard let combo else {
            hotkey.unregister()
            store(nil, for: action)
            messages[action] = nil
            return
        }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && self.combo(for: $0) == combo }) {
            messages[action] = "\(combo.display) is already the \(other.label.lowercased())."
            if let old { hotkey.register(old) }
            return
        }
        if hotkey.register(combo) {
            store(combo, for: action)
            messages[action] = nil
            unavailable = nil
        } else {
            messages[action] = Self.takenMessage(combo)
            if let old { hotkey.register(old) }
        }
    }

    /// Stops a shortcut firing while its recorder listens for a new one.
    func pause(_ action: ShortcutAction) { hotkeys[action]?.unregister() }
    func resume(_ action: ShortcutAction) { if let combo = combo(for: action) { hotkeys[action]?.register(combo) } }

    static func takenMessage(_ combo: KeyCombo) -> String {
        "\(combo.display) is taken by another app. Choose another shortcut in Settings."
    }
}
