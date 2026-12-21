import Foundation
@testable import Capture
@testable import CaptureCore
import CaptureTestSupport

/// The Mac around the app model: front app, URLs opened, login item, wake, screenshot settings.
@MainActor
final class FakeSystem: SystemServices {
    var front: FrontApp?
    var opened: [URL] = []
    var screenCaptureAllowed = true
    var launchAtLogin = false
    var computerName = "Test Mac"
    var wake: (@MainActor () -> Void)?
    var screenshots = ScreenshotSettings.read(screencapture: ["location": NSTemporaryDirectory(), "target": "file"],
                                              symbolicHotkeys: [:], home: URL(fileURLWithPath: NSTemporaryDirectory()))

    func frontApp() -> FrontApp? { front }
    func open(_ url: URL) { opened.append(url) }
    func appURL(bundleID: String) -> URL? { nil }
    func onWake(_ handler: @escaping @MainActor () -> Void) { wake = handler }
    func screenshotSettings() -> ScreenshotSettings { screenshots }
}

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

/// A realtime listener that runs until cancelled (signed out) or `endAll()`.
final class FakeRealtime: RealtimeListening, @unchecked Sendable {
    private let state = Locked((runs: 0, cancelled: 0, ended: false))
    var runs: Int { state.get().runs }
    var cancelled: Int { state.get().cancelled }

    func run(onEvent: @escaping @Sendable (RealtimeEvent) async -> Void,
             onConnect: @escaping @Sendable (_ isReconnect: Bool) async -> Void) async {
        state.mutate { $0.runs += 1; $0.ended = false }
        while !Task.isCancelled, !state.get().ended {
            try? await Task.sleep(for: .milliseconds(5))
        }
        if Task.isCancelled { state.mutate { $0.cancelled += 1 } }
    }

    /// Every running listener returns, as after a 401.
    func endAll() { state.mutate { $0.ended = true } }
}

final class FakeFolderWatcher: FolderWatching {
    var started = false
    var stopped = false
    func start() -> Bool { started = true; return true }
    func stop() { stopped = true }
}

@MainActor
final class FakeClipboardWatcher: ClipboardWatching {
    var started = false
    func start() { started = true }
}
