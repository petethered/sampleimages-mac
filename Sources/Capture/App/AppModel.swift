import AppKit
import CaptureCore
import CapturePlatform
import Observation
import ServiceManagement
import SystemConfiguration
import os

/// The app's global shortcuts.
enum ShortcutAction: CaseIterable {
    case capture, scrollingCapture

    /// As the Settings row names it.
    var label: String {
        switch self {
        case .capture: "Capture shortcut"
        case .scrollingCapture: "Scrolling capture shortcut"
        }
    }
}

/// Builds the app's object graph once at launch and holds the state the views show.
@MainActor
@Observable
final class AppModel {
    struct Account: Equatable {
        var email: String
        var verified: Bool
    }

    let settings: AppSettings
    let engine: CaptureEngine
    /// Sparkle updates (feed and key in Info.plist).
    let updater = Updater()
    /// Nil when signed out.
    private(set) var account: Account? {
        didSet { engine.signedIn = account != nil }
    }
    private(set) var signInError: String?
    private(set) var signingIn = false
    private(set) var screenshotSettings = ScreenshotSettings.current()
    private(set) var folderWatching = false
    /// Shown in Settings next to each shortcut recorder.
    private(set) var shortcutMessages: [ShortcutAction: String] = [:]
    /// Shown in the menu when a saved shortcut couldn't be registered at launch.
    private(set) var shortcutUnavailable: String?

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let tokens: TokenStoring
    @ObservationIgnored private let store: LocalStore
    @ObservationIgnored private let queue: UploadQueue
    @ObservationIgnored private var pasteboardWatcher: PasteboardWatcher!
    @ObservationIgnored private var folderWatcher: FolderWatcher?
    @ObservationIgnored private var watchedFolder: URL?
    @ObservationIgnored private var hotkeys: [ShortcutAction: GlobalHotkey] = [:]
    @ObservationIgnored private let interactive: InteractiveCapture
    @ObservationIgnored private var scrolling: ScrollingCapture!
    @ObservationIgnored private let writer: ClipboardWriter
    @ObservationIgnored private var timers: [Timer] = []
    /// Whether the live-updates listener is running (shown in Settings).
    private(set) var liveUpdatesOn = false
    @ObservationIgnored private var realtime: Task<Void, Never>?
    @ObservationIgnored private var realtimeID: UUID?
    @ObservationIgnored private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "app")

    static let screenRecordingSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    static let hotkeyCaptureDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "com.meezer.capturesampleimages/hotkey")

    init() {
        let settings = AppSettings()
        let tokens = KeychainTokenStore()
        let api = APIClient(base: settings.apiBase, token: { tokens.read() })
        let store = LocalStore()
        let queue = UploadQueue(store: store, api: api)
        var watcherRef: PasteboardWatcher?
        let writer = ClipboardWriter { count in watcherRef?.ignore(changeCount: count) }
        self.settings = settings
        self.tokens = tokens
        self.api = api
        self.store = store
        self.queue = queue
        self.writer = writer
        interactive = InteractiveCapture(cacheDir: Self.hotkeyCaptureDir)
        engine = CaptureEngine(settings: settings, store: store, queue: queue, api: api, analyzer: VisionAnalyzer(),
                               context: ContextProvider(), writer: writer)

        pasteboardWatcher = PasteboardWatcher(settings: settings) { [weak self] data in
            self?.ingest(data, source: .clipboard, filename: nil)
        }
        watcherRef = pasteboardWatcher
        scrolling = ScrollingCapture(onFinish: { [weak self] png, source, clipboard in
            guard let engine = self?.engine else { return }
            guard let png else {
                engine.announce("Couldn't make the scrolling capture: try a smaller area")
                return
            }
            Task {
                let id = await engine.ingest(png, source: .hotkey, frontmost: source, filename: nil,
                                             copyLink: .whenUploaded(clipboardChangeCount: clipboard))
                if id == nil { engine.announce("Couldn't save the scrolling capture") }
            }
        }, onDenied: { [weak self] in self?.screenRecordingDenied() })
        hotkeys[.capture] = GlobalHotkey { [weak self] in self?.interactiveCapture() }
        hotkeys[.scrollingCapture] = GlobalHotkey { [weak self] in self?.startScrollingCapture() }
        start()
    }

    private func start() {
        pasteboardWatcher.start()
        for action in ShortcutAction.allCases {
            if let combo = combo(for: action), hotkeys[action]?.register(combo) != true {
                shortcutUnavailable = shortcutUnavailable ?? Self.takenMessage(combo)
            }
        }
        engine.signedIn = tokens.read() != nil
        refreshFolderWatcher()
        let engine = self.engine
        Task { await engine.reload() }
        Task { [queue] in
            await queue.run { [weak self] record in
                await engine.recordDidChange(record)
                await self?.afterRecordChange(record)
            }
        }
        if tokens.read() != nil {
            Task { await loadAccount() }
            startRealtime()
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            // Scheduled from the main actor, so it fires on the main run loop.
            MainActor.assumeIsolated { self?.refreshFolderWatcher() }
        })
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // queue: .main delivers on the main thread.
            MainActor.assumeIsolated {
                self?.refreshFolderWatcher()
                Task {
                    await self?.queue.kick()
                    await self?.refreshAccountIfStale()
                }
            }
        }
    }

    // MARK: - Capture sources

    private func currentFrontApp() -> FrontApp? {
        NSWorkspace.shared.frontmostApplication.map(FrontApp.init)
    }

    private func ingest(_ data: Data, source: CaptureSource, filename: String?) {
        let front = currentFrontApp()
        Task { await engine.ingest(data, source: source, frontmost: front, filename: filename) }
    }

    /// Images dropped on the menu-bar icon or the open menu. Runs during the drop: the
    /// pasteboard is read and file promises are taken up now, while the drag is still live;
    /// waiting for promises and downloads happens in the background.
    func ingestDrop(_ pasteboard: NSPasteboard) {
        let (items, skipped) = DropReader.items(from: pasteboard)
        let receivers = (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? []
        let promises = receivers.map { PendingPromise($0) }
        let front = currentFrontApp()
        let engine = self.engine
        Task {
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
        let front = currentFrontApp()
        Task {
            guard let file = await interactive.capture() else {
                if !CGPreflightScreenCaptureAccess() { screenRecordingDenied() }
                return
            }
            await ingestFile(file, source: .hotkey, frontmost: front, filename: nil, deleteAfter: true)
        }
    }

    private func screenRecordingDenied() {
        engine.announce("Allow SampleImages in System Settings → Privacy & Security → Screen Recording")
        NSWorkspace.shared.open(Self.screenRecordingSettings)
    }

    /// Starts, stops or moves the folder watcher to match the settings.
    func refreshFolderWatcher() {
        screenshotSettings = ScreenshotSettings.current()
        let want = shouldWatch(settings.folderWatch, screenshotSettings)
        let folder = screenshotSettings.location
        if want, folderWatcher != nil, watchedFolder == folder { return }
        folderWatcher?.stop()
        folderWatcher = nil
        watchedFolder = nil
        folderWatching = false
        guard want else { return }
        let watcher = FolderWatcher(directory: folder, since: Date()) { [weak self] url in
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
        let front = currentFrontApp()
        Task { await ingestFile(url, source: .folder, frontmost: front, filename: url.lastPathComponent, deleteAfter: false) }
    }

    // MARK: - Account

    var deviceName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }

    func signIn(email: String, password: String, deviceName: String) async {
        signingIn = true
        signInError = nil
        defer { signingIn = false }
        let email = email.trimmingCharacters(in: .whitespaces)
        do {
            let result = try await api.signIn(email: email, password: password, deviceName: deviceName)
            try tokens.write(result.token)
            account = Account(email: email, verified: result.emailVerified)
            await queue.resumeAfterSignIn()
            await loadAccount()
            startRealtime()
        } catch let error as APIError {
            signInError = Self.signInMessage(error)
        } catch {
            // The server already made a device for this sign-in; it shows under Devices on the web.
            signInError = "Couldn't save the sign-in to the Keychain. Try again; you can remove the extra device under Devices on sampleimages.com."
        }
    }

    func signOut() {
        tokens.delete()
        account = nil
        realtime?.cancel()
        realtime = nil
        realtimeID = nil
        liveUpdatesOn = false
    }

    /// Listens for changes made elsewhere (another Mac, the web) until signed out. The client
    /// reconnects by itself, so waking from sleep needs nothing here; each (re)connect
    /// catches up on what was missed.
    private func startRealtime() {
        guard realtime == nil, tokens.read() != nil else { return }
        let client = RealtimeClient(api: api)
        let engine = self.engine
        let id = UUID()
        realtimeID = id
        liveUpdatesOn = true
        realtime = Task { [weak self] in
            await client.run(onEvent: { event in await engine.apply(event) },
                             onConnect: { _ in await engine.catchUp() })
            // Ended: signed out (401) or cancelled. A sign-out and quick sign-in may already
            // have started a newer listener; only clear the handle if it's still this one.
            if self?.realtimeID == id {
                self?.realtime = nil
                self?.realtimeID = nil
                self?.liveUpdatesOn = false
            }
        }
    }

    private func loadAccount() async {
        do {
            let me = try await api.me()
            account = Account(email: me.email, verified: me.emailVerified)
            if me.emailVerified { await queue.kick() }
        } catch APIError.unauthorized {
            signOut()
        } catch {
            // Offline: keep whatever we knew; uploads retry on their own.
            if account == nil, tokens.read() != nil { account = Account(email: "", verified: true) }
        }
    }

    private func afterRecordChange(_ record: CaptureRecord) async {
        await signOutIfTokenRevoked()
        if record.status == .uploaded { await refreshAccountIfStale() }
    }

    /// A 401 from the queue usually means the token was revoked (signed out on the web). It can
    /// also be a request that left before a fresh sign-in, so ask the server before deleting anything.
    private func signOutIfTokenRevoked() async {
        guard await queue.signedOut, tokens.read() != nil else { return }
        do {
            _ = try await api.me()
            await queue.resumeAfterSignIn()
        } catch APIError.unauthorized {
            signOut()
            engine.announce("Signed out. Sign in again to upload.")
        } catch {
            // Offline: leave it; the next kick or sign-in sorts it out.
        }
    }

    /// After an offline launch, or while waiting on verification, the account details are stale.
    private func refreshAccountIfStale() async {
        guard let account, account.email.isEmpty || !account.verified else { return }
        await loadAccount()
    }

    static func signInMessage(_ error: APIError) -> String {
        switch error {
        case .invalidLogin: "That email and password don't match an account."
        case .rateLimited: "Too many sign-in attempts. Wait 15 minutes and try again."
        case .network: "Can't reach api.sampleimages.com. Check your connection."
        default: "Sign-in failed. Try again in a minute."
        }
    }

    // MARK: - Actions from the views

    func retry(_ id: UUID) {
        Task { await queue.retry(id) }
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
        Task {
            let ok = await engine.delete(record.id)
            deleting = false
            if ok { confirmingDelete = nil } else { deleteFailed = true }
        }
    }

    func togglePause() {
        settings.paused.toggle()
    }

    func setFolderWatch(_ mode: FolderWatchMode) {
        settings.folderWatch = mode
        refreshFolderWatcher()
    }

    func combo(for action: ShortcutAction) -> KeyCombo? {
        switch action {
        case .capture: settings.hotkey
        case .scrollingCapture: settings.scrollingHotkey
        }
    }

    private func store(_ combo: KeyCombo?, for action: ShortcutAction) {
        switch action {
        case .capture: settings.hotkey = combo
        case .scrollingCapture: settings.scrollingHotkey = combo
        }
    }

    func shortcutMessage(for action: ShortcutAction) -> String? { shortcutMessages[action] }

    /// Applies a new shortcut; keeps the old one if the system refuses it or the other shortcut has it.
    func setHotkey(_ combo: KeyCombo?, for action: ShortcutAction) {
        guard let hotkey = hotkeys[action] else { return }
        let old = self.combo(for: action)
        guard let combo else {
            hotkey.unregister()
            store(nil, for: action)
            shortcutMessages[action] = nil
            return
        }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && self.combo(for: $0) == combo }) {
            shortcutMessages[action] = "\(combo.display) is already the \(other.label.lowercased())."
            if let old { hotkey.register(old) }
            return
        }
        if hotkey.register(combo) {
            store(combo, for: action)
            shortcutMessages[action] = nil
            shortcutUnavailable = nil
        } else {
            shortcutMessages[action] = Self.takenMessage(combo)
            if let old { hotkey.register(old) }
        }
    }

    static func takenMessage(_ combo: KeyCombo) -> String {
        "\(combo.display) is taken by another app. Choose another shortcut in Settings."
    }

    /// Stops a shortcut firing while its recorder listens for a new one.
    func pauseHotkey(_ action: ShortcutAction) { hotkeys[action]?.unregister() }
    func resumeHotkey(_ action: ShortcutAction) { if let combo = combo(for: action) { hotkeys[action]?.register(combo) } }

    // MARK: - Scrolling capture

    /// From the shortcut or the menu.
    func startScrollingCapture() { scrolling.start() }

    func imageURL(_ r: CaptureRecord) -> URL {
        store.imageURL(for: r)
    }

    func thumbURL(_ r: CaptureRecord) -> URL {
        store.thumbURL(for: r)
    }

    /// The name of an installed app, for the excluded-apps list.
    func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    // MARK: - Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                log.error("launch at login: \(LogText.describe(error), privacy: .public)")
            }
        }
    }

    // MARK: - State for the views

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
