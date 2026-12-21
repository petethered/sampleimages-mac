import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import CaptureCore
@testable import CapturePlatform
import CaptureTestSupport

struct KeyComboTests {
    @Test func displayControlShift4() {
        #expect(KeyCombo.controlShift4.display == "⌃⇧4")
        #expect(KeyCombo.controlShift4.keyCode == UInt32(kVK_ANSI_4))
    }

    @Test func displayOrderIsControlOptionShiftCommand() {
        let all = KeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | shiftKey | optionKey | controlKey))
        #expect(all.display == "⌃⌥⇧⌘K")
        #expect(KeyCombo(keyCode: UInt32(kVK_F5), modifiers: UInt32(cmdKey)).display == "⌘F5")
        #expect(KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)).display == "⌥Space")
    }

    @Test func codableRoundTrip() throws {
        let data = try JSONEncoder().encode(KeyCombo.controlShift4)
        #expect(try JSONDecoder().decode(KeyCombo.self, from: data) == .controlShift4)
    }

    @Test func requiresModifier() {
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_4), flags: []) == nil)
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_4), flags: [.shift]) == nil)
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_4), flags: [.control, .shift]) == .controlShift4)
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_4), flags: [.command]) != nil)
    }

    @Test @MainActor func fromKeyEvent() throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .shift],
                                                  timestamp: 0, windowNumber: 0, context: nil, characters: "4",
                                                  charactersIgnoringModifiers: "4", isARepeat: false,
                                                  keyCode: UInt16(kVK_ANSI_4)))
        #expect(KeyCombo(event: event) == .controlShift4)
    }

    @Test @MainActor func settingsHotkeyDefaultsAndPersists() {
        let defaults = UserDefaults(suiteName: "capture-tests-\(UUID().uuidString)")!
        #expect(AppSettings(defaults: defaults).hotkey == .controlShift4)
        let custom = KeyCombo(keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(controlKey | optionKey))
        AppSettings(defaults: defaults).hotkey = custom
        #expect(AppSettings(defaults: defaults).hotkey == custom)
        AppSettings(defaults: defaults).hotkey = nil
        #expect(AppSettings(defaults: defaults).hotkey == nil)
    }

    @Test func controlShiftSDisplay() {
        #expect(KeyCombo.controlShiftS.display == "⌃⇧S")
        #expect(KeyCombo.escape.keyCode == UInt32(kVK_Escape))
        #expect(KeyCombo.escape.modifiers == 0)
    }

    @Test @MainActor func scrollingHotkeyDefaultsPersistsAndTurnsOff() {
        let defaults = UserDefaults(suiteName: "capture-tests-\(UUID().uuidString)")!
        #expect(AppSettings(defaults: defaults).scrollingHotkey == .controlShiftS)
        AppSettings(defaults: defaults).scrollingHotkey = nil
        #expect(AppSettings(defaults: defaults).scrollingHotkey == nil)
        let custom = KeyCombo(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(cmdKey | shiftKey))
        AppSettings(defaults: defaults).scrollingHotkey = custom
        #expect(AppSettings(defaults: defaults).scrollingHotkey == custom)
        #expect(AppSettings(defaults: defaults).hotkey == .controlShift4)
    }

    @Test @MainActor func hotkeysHaveDistinctIDs() {
        let a = GlobalHotkey {}, b = GlobalHotkey {}
        #expect(a.hotkeyID != b.hotkeyID)
    }
}
