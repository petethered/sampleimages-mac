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
    private(set) var hotkeys: [FakeHotkey] = []
    private(set) var folderWatchers: [FakeFolderWatcher] = []
    private(set) var scrollingStarts = 0

    init(token: String? = nil, api: FakeAPI = FakeAPI()) {
        h = EngineHarness(api: api, sleep: { try await Task.sleep(for: $0) })
        tokens = MemoryTokenStore(token)
    }

    var api: FakeAPI { h.api }

    lazy var model: AppModel = AppModel(dependencies: AppDependencies(
        settings: h.settings, tokens: tokens, api: h.api, store: h.store, queue: h.queue, engine: h.engine,
        system: system,
        makeClipboardWatcher: { _ in FakeClipboardWatcher() },
        makeFolderWatcher: { [unowned self] _, _, _ in
            let watcher = FakeFolderWatcher()
            folderWatchers.append(watcher)
            return watcher
        },
        makeHotkey: { [unowned self] onPress in
            let hotkey = FakeHotkey(onPress: onPress) { [unowned self] combo in refuseAll || refused.contains(combo) }
            hotkeys.append(hotkey)
            return hotkey
        },
        makeRealtime: { [realtime] in realtime },
        interactiveCapture: { nil },
        startScrollingCapture: { [unowned self] in scrollingStarts += 1 },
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

@MainActor
struct AppModelTests {
    // MARK: - Account

    @Test func signInSuccessShowsAccountAndStartsLive() async {
        let a = AppHarness()
        let model = await a.start()
        await model.signIn(email: " a@example.com ", password: "pw", deviceName: "Test Mac")
        await model.waitForIdle()
        #expect(model.account == AppModel.Account(email: "test@example.com", verified: true))
        #expect(a.tokens.read() == "token")
        #expect(model.signInError == nil)
        #expect(model.liveUpdatesOn)
        #expect(await eventually { a.realtime.runs == 1 })
    }

    @Test func signInWrongPasswordSaysSo() async {
        let a = AppHarness()
        a.api.signInResult.set(.failure(.invalidLogin))
        let model = await a.start()
        await model.signIn(email: "a@example.com", password: "wrong", deviceName: "Test Mac")
        #expect(model.signInError == "That email and password don't match an account.")
        #expect(model.account == nil)
        #expect(!model.liveUpdatesOn)
    }

    @Test func signInKeychainFailureMentionsExtraDevice() async {
        let a = AppHarness()
        a.tokens.failWrites = true
        let model = await a.start()
        await model.signIn(email: "a@example.com", password: "pw", deviceName: "Test Mac")
        #expect(model.signInError?.contains("remove the extra device under Devices on sampleimages.com") == true)
        #expect(model.account == nil)
    }

    @Test func signOutStopsLive() async {
        let a = AppHarness()
        let model = await a.start()
        await model.signIn(email: "a@example.com", password: "pw", deviceName: "Test Mac")
        #expect(await eventually { a.realtime.runs == 1 })
        model.signOut()
        #expect(!model.liveUpdatesOn)
        #expect(a.tokens.read() == nil)
        #expect(model.account == nil)
        #expect(await eventually { a.realtime.cancelled == 1 })
    }

    @Test func quickSignOutAndInKeepsLive() async {
        let a = AppHarness()
        let model = await a.start()
        await model.signIn(email: "a@example.com", password: "pw", deviceName: "Test Mac")
        model.signOut()
        await model.signIn(email: "a@example.com", password: "pw", deviceName: "Test Mac")
        // The first listener ends after the second started: it mustn't clear the new one.
        #expect(await eventually { a.realtime.cancelled == 1 })
        #expect(model.liveUpdatesOn)
        #expect(await eventually { a.realtime.runs == 2 })
        a.realtime.endAll()
        #expect(await eventually { !model.liveUpdatesOn })
    }

    @Test func launchSignedInLoadsAccountAndGoesLive() async {
        let a = AppHarness(token: "token")
        let model = await a.start()
        #expect(model.account == AppModel.Account(email: "test@example.com", verified: true))
        #expect(model.liveUpdatesOn)
    }

    @Test func revokedTokenSignsOutAndSays() async {
        let a = AppHarness(token: "token", api: FakeAPI(uploads: [.fail(.unauthorized)]))
        let model = await a.start()
        #expect(model.account != nil)
        a.api.meResult.set(.failure(.unauthorized))
        await a.h.engine.ingest(a.h.png, source: .clipboard, frontmost: nil, filename: nil)
        #expect(await eventually { model.account == nil })
        #expect(a.tokens.read() == nil)
        #expect(await eventually { a.h.engine.hudMessage == "Signed out. Sign in again to upload." })
    }

    // MARK: - Settings actions

    @Test func togglePauseFlipsSetting() async {
        let a = AppHarness()
        let model = await a.start()
        let before = a.h.settings.paused
        model.togglePause()
        #expect(a.h.settings.paused == !before)
    }

    @Test func folderWatchOffStopsWatcher() async {
        let a = AppHarness()
        let model = await a.start()
        model.setFolderWatch(.on)
        #expect(model.folderWatching)
        let watcher = a.folderWatchers.last
        #expect(watcher?.started == true)
        model.setFolderWatch(.off)
        #expect(!model.folderWatching)
        #expect(watcher?.stopped == true)
    }

    // MARK: - Shortcuts

    @Test func setHotkeyTakenKeepsOld() async {
        let a = AppHarness()
        let model = await a.start()
        let old = model.combo(for: .capture)
        let cmdK = KeyCombo(keyCode: 0x28, modifiers: KeyCombo.Modifier.command) // kVK_ANSI_K
        a.refused = [cmdK]
        model.setHotkey(cmdK, for: .capture)
        #expect(model.shortcutMessage(for: .capture) == "⌘K is taken by another app. Choose another shortcut in Settings.")
        #expect(model.combo(for: .capture) == old)
    }

    @Test func setHotkeyClashWithOtherAction() async {
        let a = AppHarness()
        let model = await a.start()
        model.setHotkey(.controlShift4, for: .capture)
        model.setHotkey(.controlShift4, for: .scrollingCapture)
        #expect(model.shortcutMessage(for: .scrollingCapture) == "⌃⇧4 is already the capture shortcut.")
        #expect(model.combo(for: .scrollingCapture) != .controlShift4)
    }

    @Test func refusedShortcutAtLaunchSaysTaken() async {
        let a = AppHarness()
        a.refuseAll = true
        let model = await a.start()
        #expect(model.shortcutUnavailable == AppModel.takenMessage(.controlShift4))
    }

    // MARK: - Captures

    @Test func confirmDeleteFailureKeepsConfirmation() async throws {
        let a = AppHarness()
        let model = await a.start()
        let record = try await a.h.uploadedRecord(age: 0, remote: .sample())
        a.api.deleteError.set(.network("offline"))
        model.askToDelete(record)
        model.confirmDelete()
        await model.waitForIdle()
        #expect(model.confirmingDelete != nil)
        #expect(model.deleteFailed)
        a.api.deleteError.set(nil)
        model.confirmDelete()
        await model.waitForIdle()
        #expect(model.confirmingDelete == nil)
    }

    @Test func retryRequeues() async throws {
        let a = AppHarness()
        let model = await a.start()
        var failed = CaptureRecord.sample(status: .failed("Server error"))
        failed.imageFile = "x.png"
        try await a.h.store.add(failed, image: a.h.png, thumb: Data())
        model.retry(failed.id)
        await model.waitForIdle()
        let status = await a.h.store.record(id: failed.id)?.status
        #expect(status != .failed("Server error"))
    }
}
