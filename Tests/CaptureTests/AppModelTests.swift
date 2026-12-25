import Foundation
import Testing
@testable import Capture
@testable import CaptureCore
import CaptureTestSupport

/// These tests poll and wait on real tasks: a time limit turns a hang into a named failure.
@MainActor
@Suite(.timeLimit(.minutes(1)))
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
        a.realtime.holdAfterCancel()
        let model = await a.start()
        await model.signIn(email: "a@example.com", password: "pw", deviceName: "Test Mac")
        #expect(await eventually { a.realtime.runs == 1 })
        model.signOut()
        await model.signIn(email: "a@example.com", password: "pw", deviceName: "Test Mac")
        #expect(await eventually { a.realtime.runs == 2 })
        // The first listener ends only now, after the second started: it mustn't clear the new one.
        a.realtime.release()
        await model.realtime.waitForListenerExit()
        #expect(a.realtime.returned == 1)
        #expect(model.liveUpdatesOn)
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

    // MARK: - Launch

    @Test func clipboardImagesBecomeCaptures() async {
        let a = AppHarness()
        let model = await a.start()
        #expect(a.clipboardWatcher?.started == true)
        a.clipboardWatcher?.onImage(a.h.png)
        await model.waitForIdle()
        #expect(a.h.engine.records.count == 1)
        #expect(a.h.engine.records.first?.source == .clipboard)
    }

    @Test func launchSignedOutTellsTheEngine() async {
        let a = AppHarness()
        _ = await a.start()
        #expect(!a.h.engine.signedIn)
    }

    @Test func wakeRefreshesFolderAndStaleAccount() async {
        let a = AppHarness(token: "token")
        a.api.meResult.set(.failure(.network("offline")))
        let model = await a.start()
        #expect(model.account == AppModel.Account(email: "", verified: true))
        let watchersBefore = a.folderWatchers.count
        a.system.screenshots = ScreenshotSettings.read(screencapture: ["location": NSTemporaryDirectory() + "moved", "target": "file"],
                                                       symbolicHotkeys: [:], home: URL(fileURLWithPath: NSTemporaryDirectory()))
        a.api.meResult.set(.success(("test@example.com", true)))
        a.system.wake?()
        await model.waitForIdle()
        #expect(a.folderWatchers.count == watchersBefore + 1)
        #expect(model.account == AppModel.Account(email: "test@example.com", verified: true))
    }

    @Test func shortcutsRunTheirCaptures() async {
        let a = AppHarness()
        a.system.screenCaptureAllowed = false
        let model = await a.start()
        for hotkey in a.hotkeys { hotkey.onPress() }
        await model.waitForIdle()
        #expect(a.scrollingStarts == 1)
        // Control-Shift-4 gave nothing and Screen Recording is off: say so and open the setting.
        #expect(a.system.opened == [AppModel.screenRecordingSettings])
        #expect(a.h.engine.hudMessage?.contains("Screen Recording") == true)
    }

    @Test func hotkeyCaptureFileIsIngestedAndRemoved() async throws {
        let a = AppHarness()
        let file = FileManager.default.temporaryDirectory.appending(path: "hotkey-\(UUID().uuidString).png")
        try a.h.png.write(to: file)
        a.interactiveResult = file
        let model = await a.start()
        for hotkey in a.hotkeys { hotkey.onPress() }
        await model.waitForIdle()
        #expect(a.h.engine.records.first?.source == .hotkey)
        #expect(!FileManager.default.fileExists(atPath: file.path))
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
        // …and the system still has the old one.
        #expect(a.hotkeys.contains { $0.registered == old })
    }

    @Test func setHotkeyClashWithOtherAction() async {
        let a = AppHarness()
        let model = await a.start()
        model.setHotkey(.controlShift4, for: .capture)
        model.setHotkey(.controlShift4, for: .scrollingCapture)
        #expect(model.shortcutMessage(for: .scrollingCapture) == "⌃⇧4 is already the capture shortcut.")
        #expect(model.combo(for: .scrollingCapture) == .controlShiftS)
    }

    @Test func refusedShortcutAtLaunchSaysTaken() async {
        let a = AppHarness()
        a.refuseAll = true
        let model = await a.start()
        #expect(model.shortcutUnavailable == ShortcutController.takenMessage(.controlShift4))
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
        #expect(status == .queued || status == .uploading || status == .uploaded)
    }
}
