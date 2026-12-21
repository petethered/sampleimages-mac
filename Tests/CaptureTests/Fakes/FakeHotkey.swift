import Foundation
@testable import Capture
@testable import CaptureCore
import CaptureTestSupport

/// A global shortcut that registers unless `refuses` says another app has the combo.
@MainActor
final class FakeHotkey: GlobalHotkeyRegistering {
    private(set) var registered: KeyCombo?
    let onPress: () -> Void
    private let refuses: (KeyCombo) -> Bool

    init(onPress: @escaping () -> Void, refuses: @escaping (KeyCombo) -> Bool) {
        self.onPress = onPress
        self.refuses = refuses
    }

    @discardableResult func register(_ combo: KeyCombo) -> Bool {
        guard !refuses(combo) else { return false }
        registered = combo
        return true
    }

    func unregister() { registered = nil }
}
