import Foundation

/// A keyboard shortcut in Carbon terms (virtual key code plus Carbon modifier masks),
/// which is what `RegisterEventHotKey` takes.
public struct KeyCombo: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public static let controlShift4 = KeyCombo(keyCode: KeyCode.ansi4, modifiers: Modifier.control | Modifier.shift)
    /// The scrolling capture default.
    public static let controlShiftS = KeyCombo(keyCode: KeyCode.ansiS, modifiers: Modifier.control | Modifier.shift)
    /// Esc on its own: only ever registered for the length of a scrolling capture.
    public static let escape = KeyCombo(keyCode: KeyCode.escape, modifiers: 0)

    /// Carbon virtual key codes for the presets (`kVK_*` in Carbon.HIToolbox), so core needs no Carbon.
    public enum KeyCode {
        public static let ansiS: UInt32 = 0x01      // kVK_ANSI_S
        public static let ansi4: UInt32 = 0x15      // kVK_ANSI_4
        public static let escape: UInt32 = 0x35     // kVK_Escape
    }

    /// Carbon modifier masks (`cmdKey`, `shiftKey`, `optionKey`, `controlKey` in Carbon.HIToolbox).
    public enum Modifier {
        public static let command: UInt32 = 0x0100  // cmdKey
        public static let shift: UInt32 = 0x0200    // shiftKey
        public static let option: UInt32 = 0x0800   // optionKey
        public static let control: UInt32 = 0x1000  // controlKey
    }
}
