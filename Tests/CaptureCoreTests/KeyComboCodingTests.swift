import Foundation
import Testing
import CaptureCore

/// KeyCombo's stored form and presets, with no AppKit: saved shortcuts must keep loading.
struct KeyComboCodingTests {
    @Test func decodesStoredPresetBytes() throws {
        // The JSON AppSettings has stored since 1.0.0 for ⌃⇧4, ⌃⇧S and Esc.
        let four = try JSONDecoder().decode(KeyCombo.self, from: Data(#"{"keyCode":21,"modifiers":4608}"#.utf8))
        #expect(four == .controlShift4)
        let s = try JSONDecoder().decode(KeyCombo.self, from: Data(#"{"keyCode":1,"modifiers":4608}"#.utf8))
        #expect(s == .controlShiftS)
        let esc = try JSONDecoder().decode(KeyCombo.self, from: Data(#"{"keyCode":53,"modifiers":0}"#.utf8))
        #expect(esc == .escape)
    }

    @Test func encodesTheSameBytes() throws {
        let data = try JSONEncoder().encode(KeyCombo.controlShift4)
        let back = try JSONSerialization.jsonObject(with: data) as? [String: Int]
        #expect(back == ["keyCode": 21, "modifiers": 4608])
    }
}
