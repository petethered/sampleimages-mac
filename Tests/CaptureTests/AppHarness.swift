import Foundation
import Testing
@testable import Capture
@testable import CaptureCore
import CaptureTestSupport

/// An app model built from fakes: the engine harness's store, queue and API, an in-memory
/// token, and a fake Mac.
@MainActor
final class AppHarness {
    let h: EngineHarness
    let tokens: MemoryTokenStore
    let system = FakeSystem()
    let realtime = FakeRealtime()
    var refused: [KeyCombo] = []
    var refuseAll = false
    /// What Control-Shift-4's area capture gives (nil: cancelled or refused).
    var interactiveResult: URL?
    private(set) var hotkeys: [FakeHotkey] = []
    private(set) var folderWatchers: [FakeFolderWatcher] = []
    private(set) var clipboardWatcher: FakeClipboardWatcher?
    private(set) var scrollingStarts = 0

    init(token: String? = nil, api: FakeAPI = FakeAPI()) {
        h = EngineHarness(api: api, sleep: { try await Task.sleep(for: $0) })
        tokens = MemoryTokenStore(token)
    }

    var api: FakeAPI { h.api }

    lazy var model: AppModel = AppModel(dependencies: AppDependencies(
        settings: h.settings, tokens: tokens, api: h.api, store: h.store, queue: h.queue, engine: h.engine,
        system: system,
        makeClipboardWatcher: { [weak self] onImage in
            let watcher = FakeClipboardWatcher(onImage: onImage)
            self?.clipboardWatcher = watcher
            return watcher
        },
        makeFolderWatcher: { [weak self] _, _, _ in
            let watcher = FakeFolderWatcher()
            self?.folderWatchers.append(watcher)
            return watcher
        },
        makeHotkey: { [weak self] onPress in
            let hotkey = FakeHotkey(onPress: onPress) { [weak self] combo in
                guard let self else { return false }
                return refuseAll || refused.contains(combo)
            }
            self?.hotkeys.append(hotkey)
            return hotkey
        },
        makeRealtime: { [realtime] in realtime },
        interactiveCapture: { @MainActor [weak self] in self?.interactiveResult },
        startScrollingCapture: { [weak self] in self?.scrollingStarts += 1 },
        startTimers: false))

    /// Builds the model and lets its launch work finish.
    func start() async -> AppModel {
        let model = self.model
        await model.waitForIdle()
        return model
    }
}

/// Polls until `condition` holds, for work the model hands to the upload queue or realtime.
@MainActor
func eventually(_ condition: () -> Bool, timeout: Duration = .seconds(5)) async -> Bool {
    let clock = ContinuousClock()
    let end = clock.now + timeout
    while clock.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
