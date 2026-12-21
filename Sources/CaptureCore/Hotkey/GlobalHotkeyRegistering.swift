/// A system-wide shortcut that can be registered and unregistered. `GlobalHotkey`
/// (CapturePlatform) implements it with Carbon; app tests use a fake.
@MainActor
public protocol GlobalHotkeyRegistering: AnyObject {
    /// False if the system refused the combo (another app has it).
    @discardableResult func register(_ combo: KeyCombo) -> Bool
    func unregister()
}
