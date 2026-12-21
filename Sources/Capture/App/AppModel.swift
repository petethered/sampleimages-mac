import AppKit
import CaptureCore
import CapturePlatform
import Observation
import os

/// What the views bind to: the capture sources, the account, the shortcuts and the menu's
/// state. Built from `AppDependencies` (`AppModel.live()` at launch, fakes in tests); the
/// account, live updates and shortcuts are `AccountSession`, `RealtimeRunner` and
/// `ShortcutController`.
@MainActor
@Observable
final class AppModel {
    typealias Account = AccountSession.Account

    let settings: AppSettings
    let engine: CaptureEngine
    /// Sparkle updates (feed and key in Info.plist). Made on first use: `live()` touches it at
    /// launch, and tests never do, so they don't start Sparkle.
    @ObservationIgnored lazy var updater = Updater()
    private(set) var screenshotSettings: ScreenshotSettings
    private(set) var folderWatching = false

    @ObservationIgnored let session: AccountSession
    @ObservationIgnored let realtime: RealtimeRunner
    @ObservationIgnored let shortcuts: ShortcutController
    @ObservationIgnored private let deps: AppDependencies
    @ObservationIgnored private var clipboardWatcher: ClipboardWatching?
    @ObservationIgnored private var folderWatcher: FolderWatching?
    @ObservationIgnored private var watchedFolder: URL?
    @ObservationIgnored private var timers: [Timer] = []
    /// Work the model started, each removed when it finishes (tests wait on it).
    @ObservationIgnored private var work: [UUID: Task<Void, Never>] = [:]

    static let screenRecordingSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    init(dependencies deps: AppDependencies) {
        self.deps = deps
        settings = deps.settings
        engine = deps.engine
        screenshotSettings = deps.system.screenshotSettings()
        realtime = RealtimeRunner(tokens: deps.tokens, engine: deps.engine, makeListener: deps.makeRealtime)
        session = AccountSession(api: deps.api, tokens: deps.tokens, queue: deps.queue, engine: deps.engine, realtime: realtime)
        shortcuts = ShortcutController(settings: deps.settings)
        shortcuts.install(deps.makeHotkey, actions: [
            .capture: { [weak self] in self?.interactiveCapture() },
            .scrollingCapture: { [weak self] in self?.startScrollingCapture() },
        ])
        clipboardWatcher = deps.makeClipboardWatcher { [weak self] data in
            self?.ingest(data, source: .clipboard, filename: nil)
        }
        start()
    }

    private func start() {
        clipboardWatcher?.start()
        shortcuts.registerSaved()
        engine.signedIn = session.hasToken
        refreshFolderWatcher()
        let engine = self.engine
        track { await engine.reload() }
        Task { [deps] in
            // Runs for the app's lifetime, so it isn't tracked.
            await deps.queue.run { [weak self] record in
                await engine.recordDidChange(record)
                await self?.session.afterRecordChange(record)
            }
        }
        if session.hasToken {
            track { [session] in await session.loadAccount() }
            realtime.start()
        }
        if deps.startTimers {
            timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                // Scheduled from the main actor, so it fires on the main run loop.
                MainActor.assumeIsolated { self?.refreshFolderWatcher() }
            })
        }
        deps.system.onWake { [weak self] in
            guard let self else { return }
            refreshFolderWatcher()
            track { [deps, session] in
                await deps.queue.kick()
                await session.refreshAccountIfStale()
            }
        }
    }

    /// Runs `job` as a task the model keeps until it finishes, so tests can wait for it.
    func track(_ job: @escaping @MainActor () async -> Void) {
        let id = UUID()
        work[id] = Task {
            await job()
            self.work[id] = nil
        }
    }

    /// Waits until every task the model started has finished (tests only).
    func waitForIdle() async {
        while let task = work.values.first {
            await task.value
        }
    }

    // MARK: - Capture sources

    private func ingest(_ data: Data, source: CaptureSource, filename: String?) {
        let front = deps.system.frontApp()
        let engine = self.engine
        track { await engine.ingest(data, source: source, frontmost: front, filename: filename) }
    }

    /// Images dropped on the menu-bar icon or the open menu. Runs during the drop: the
    /// pasteboard is read and file promises are taken up now, while the drag is still live;
    /// waiting for promises and downloads happens in the background.
    func ingestDrop(_ pasteboard: NSPasteboard) {
        let (items, skipped) = DropReader.items(from: pasteboard)
        let receivers = (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? []
        let promises = receivers.map { PendingPromise($0) }
        let front = deps.system.frontApp()
        let engine = self.engine
        track {
            let loaded = await DropLoader.load(items, promises: promises, fetcher: RemoteImageFetcher())
            await engine.ingestDropped(loaded.images, skipped: skipped + loaded.skipped,
                                       failedDownloads: loaded.failedDownloads, frontmost: front)
        }
    }

    /// Reads a file off the main thread and ingests it. `deleteAfter` is only for the app's own cache files.
    private func ingestFile(_ url: URL, source: CaptureSource, frontmost: FrontApp?, filename: String?, deleteAfter: Bool) async {
        let data = await Task.detached { try? Data(contentsOf: url) }.value
        if deleteAfter { try? FileManager.default.removeItem(at: url) }
        guard let data else { return }
        await engine.ingest(data, source: source, frontmost: frontmost, filename: filename)
    }

    private func interactiveCapture() {
        let front = deps.system.frontApp()
        track { [deps] in
            guard let file = await deps.interactiveCapture() else {
                if !deps.system.screenCaptureAllowed { self.screenRecordingDenied() }
                return
            }
            await self.ingestFile(file, source: .hotkey, frontmost: front, filename: nil, deleteAfter: true)
        }
    }

    func screenRecordingDenied() {
        engine.announce("Allow SampleImages in System Settings → Privacy & Security → Screen Recording")
        deps.system.open(Self.screenRecordingSettings)
    }

    /// Starts, stops or moves the folder watcher to match the settings.
    func refreshFolderWatcher() {
        screenshotSettings = deps.system.screenshotSettings()
        let want = shouldWatch(settings.folderWatch, screenshotSettings)
        let folder = screenshotSettings.location
        if want, folderWatcher != nil, watchedFolder == folder { return }
        folderWatcher?.stop()
        folderWatcher = nil
        watchedFolder = nil
        folderWatching = false
        guard want else { return }
        let watcher = deps.makeFolderWatcher(folder, Date()) { [weak self] url in
            Task { @MainActor in self?.ingestFolderFile(url) }
        }
        // If the folder can't be opened (e.g. an unmounted drive), the 60 s refresh tries again.
        guard watcher.start() else { return }
        folderWatcher = watcher
        watchedFolder = folder
        folderWatching = true
    }

    private func ingestFolderFile(_ url: URL) {
        guard !settings.paused else { return }
        let front = deps.system.frontApp()
        track { await self.ingestFile(url, source: .folder, frontmost: front, filename: url.lastPathComponent, deleteAfter: false) }
    }

    // MARK: - Account

    var account: Account? { session.account }
    var signInError: String? { session.signInError }
    var signingIn: Bool { session.signingIn }
    /// Whether the live-updates listener is running (shown in Settings).
    var liveUpdatesOn: Bool { realtime.isOn }
    var deviceName: String { deps.system.computerName }

    func signIn(email: String, password: String, deviceName: String) async {
        await session.signIn(email: email, password: password, deviceName: deviceName)
    }

    func signOut() { session.signOut() }

    static func signInMessage(_ error: APIError) -> String { AccountSession.signInMessage(error) }

    // MARK: - Actions from the views

    func retry(_ id: UUID) {
        track { [deps] in await deps.queue.retry(id) }
    }

    /// The capture the menu is asking about ("Delete this capture?"), and whether the last try failed.
    var confirmingDelete: CaptureRecord?
    var deleteFailed = false
    var deleting = false

    func askToDelete(_ record: CaptureRecord) {
        deleteFailed = false
        confirmingDelete = record
    }

    func cancelDelete() {
        confirmingDelete = nil
        deleteFailed = false
    }

    /// Deletes the capture being confirmed; on failure the confirmation stays open and says so.
    func confirmDelete() {
        guard let record = confirmingDelete, !deleting else { return }
        deleting = true
        track {
            let ok = await self.engine.delete(record.id)
            self.deleting = false
            if ok { self.confirmingDelete = nil } else { self.deleteFailed = true }
        }
    }

    func togglePause() {
        settings.paused.toggle()
    }

    func setFolderWatch(_ mode: FolderWatchMode) {
        settings.folderWatch = mode
        refreshFolderWatcher()
    }

    // MARK: - Shortcuts

    var shortcutUnavailable: String? { shortcuts.unavailable }
    func combo(for action: ShortcutAction) -> KeyCombo? { shortcuts.combo(for: action) }
    func shortcutMessage(for action: ShortcutAction) -> String? { shortcuts.messages[action] }
    func setHotkey(_ combo: KeyCombo?, for action: ShortcutAction) { shortcuts.set(combo, for: action) }
    static func takenMessage(_ combo: KeyCombo) -> String { ShortcutController.takenMessage(combo) }
    /// Stops a shortcut firing while its recorder listens for a new one.
    func pauseHotkey(_ action: ShortcutAction) { shortcuts.pause(action) }
    func resumeHotkey(_ action: ShortcutAction) { shortcuts.resume(action) }

    /// Scrolling capture, from the shortcut or the menu.
    func startScrollingCapture() { deps.startScrollingCapture() }

    // MARK: - State for the views

    func imageURL(_ r: CaptureRecord) -> URL { deps.store.imageURL(for: r) }
    func thumbURL(_ r: CaptureRecord) -> URL { deps.store.thumbURL(for: r) }

    /// The name of an installed app, for the excluded-apps list.
    func appName(_ bundleID: String) -> String {
        guard let url = deps.system.appURL(bundleID: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    var launchAtLogin: Bool {
        get { deps.system.launchAtLogin }
        set { deps.system.launchAtLogin = newValue }
    }

    var heldMessage: String? {
        for r in engine.records { if case .held(let m) = r.status { return m } }
        return nil
    }

    var menuBarSymbol: String {
        if settings.paused { return "pause.circle" }
        let records = engine.records
        let needsAttention = records.contains {
            switch $0.status {
            case .failed, .held: true
            default: false
            }
        }
        if account == nil || needsAttention { return "exclamationmark.triangle" }
        if records.contains(where: { $0.status == .uploading || $0.status == .queued }) { return "arrow.up.circle" }
        return "camera.viewfinder"
    }
}
