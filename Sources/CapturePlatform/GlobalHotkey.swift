import AppKit
import Carbon.HIToolbox
import CaptureCore

/// A system-wide shortcut through Carbon's `RegisterEventHotKey`. Unlike a global event
/// monitor, it needs no Accessibility permission.
///
/// Instances live as long as the app: the Carbon handler holds an unretained pointer to the
/// instance and is never removed, so create each one once and keep it (register and unregister
/// as often as needed).
@MainActor
public final class GlobalHotkey: GlobalHotkeyRegistering {
    private let onPress: () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4350_5452 // "CPTR"
    private static var nextID: UInt32 = 1
    /// Each instance's own id: with several shortcuts registered, every handler sees every
    /// press with this app's signature, and only the matching id may act on it.
    let hotkeyID: UInt32

    public init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        hotkeyID = Self.nextID
        Self.nextID += 1
    }

    /// Registers `combo`, replacing any earlier one. False if the system refuses it
    /// (usually because another app holds that shortcut).
    @discardableResult
    public func register(_ combo: KeyCombo) -> Bool {
        unregister()
        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: hotkeyID)
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        hotKey = ref
        return true
    }

    public func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
            guard id.signature == GlobalHotkey.signature, id.id == hotkey.hotkeyID else { return OSStatus(eventNotHandledErr) }
            // Carbon delivers application events on the main thread.
            MainActor.assumeIsolated { hotkey.onPress() }
            return noErr
        }, 1, &spec, me, &handler)
        if status != noErr { handler = nil }
    }
}
