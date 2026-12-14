import Foundation
import Testing
@testable import CaptureCore

struct ScreenshotSettingsTests {
    let home = URL(fileURLWithPath: "/Users/tester")

    private func hotkey(_ enabled: Bool) -> [String: Any] {
        ["enabled": enabled, "value": ["type": "standard", "parameters": [52, 21, 1_179_648]]]
    }

    @Test func petesMac() {
        // Real values from Pete's Mac on 2026-12-14.
        let s = ScreenshotSettings.read(
            screencapture: ["location": "~/Documents/ScreenshotsMacMini2025", "target": "file", "show-thumbnail": 0],
            symbolicHotkeys: ["28": hotkey(false), "29": hotkey(true), "30": hotkey(false), "31": hotkey(true)],
            home: home)
        #expect(s.location == URL(fileURLWithPath: "/Users/tester/Documents/ScreenshotsMacMini2025"))
        #expect(s.target == "file")
        #expect(s.saveShortcutsEnabled)
        #expect(shouldWatch(.auto, s))
        #expect(!shouldWatch(.off, s))
    }

    @Test func clipboardTargetDoesNotWatch() {
        let s = ScreenshotSettings.read(screencapture: ["target": "clipboard"], symbolicHotkeys: [:], home: home)
        #expect(!shouldWatch(.auto, s))
        #expect(shouldWatch(.on, s))
    }

    @Test func allSaveShortcutsOffDoesNotWatch() {
        let s = ScreenshotSettings.read(screencapture: [:],
                                        symbolicHotkeys: ["28": hotkey(false), "30": hotkey(false), "184": hotkey(false)],
                                        home: home)
        #expect(!s.saveShortcutsEnabled)
        #expect(!shouldWatch(.auto, s))
    }

    @Test func defaultLocationIsDesktop() {
        let s = ScreenshotSettings.read(screencapture: [:], symbolicHotkeys: [:], home: home)
        #expect(s.location == URL(fileURLWithPath: "/Users/tester/Desktop"))
        #expect(s.target == nil)
        #expect(s.saveShortcutsEnabled)
    }

    @Test func absoluteLocationKept() {
        let s = ScreenshotSettings.read(screencapture: ["location": "/Volumes/Shots/"], symbolicHotkeys: [:], home: home)
        #expect(s.location.path == "/Volumes/Shots")
    }

    @Test func currentReadsThisMac() {
        let s = ScreenshotSettings.current()
        #expect(s.location.isFileURL)
    }
}
