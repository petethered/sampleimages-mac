import AppKit
import CaptureCore
import CapturePlatform

extension AppModel {
    static let hotkeyCaptureDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "com.meezer.capturesampleimages/hotkey")

    /// The app as it runs: the Keychain, the live API, the real store, pasteboard, hotkeys,
    /// screen capture and Sparkle.
    static func live() -> AppModel {
        let settings = AppSettings()
        let tokens = KeychainTokenStore()
        let api = APIClient(base: settings.apiBase, token: { tokens.read() })
        let store = LocalStore()
        let queue = UploadQueue(store: store, api: api)
        // The writer tells the watcher to skip the app's own writes; the watcher is made below.
        let watcherRef = WeakRef<PasteboardWatcher>()
        let writer = ClipboardWriter { count in watcherRef.value?.ignore(changeCount: count) }
        let engine = CaptureEngine(settings: settings, store: store, queue: queue, api: api, analyzer: VisionAnalyzer(),
                                   contextProvider: ContextProvider(), writer: writer)
        let interactive = InteractiveCapture(cacheDir: hotkeyCaptureDir)
        let modelRef = WeakRef<AppModel>()
        let scrolling = ScrollingCapture(onFinish: { png, source, clipboard in
            guard let png else {
                engine.announce("Couldn't make the scrolling capture: try a smaller area")
                return
            }
            Task {
                let id = await engine.ingest(png, source: .hotkey, frontmost: source, filename: nil,
                                             copyLink: .whenUploaded(clipboardChangeCount: clipboard))
                if id == nil { engine.announce("Couldn't save the scrolling capture") }
            }
        }, onDenied: { modelRef.value?.screenRecordingDenied() })

        let model = AppModel(dependencies: AppDependencies(
            settings: settings, tokens: tokens, api: api, store: store, queue: queue, engine: engine,
            system: LiveSystem(),
            makeClipboardWatcher: { onImage in
                let watcher = PasteboardWatcher(settings: settings, onImage: onImage)
                watcherRef.value = watcher
                return watcher
            },
            makeFolderWatcher: { folder, since, onFile in FolderWatcher(directory: folder, since: since, onFile: onFile) },
            makeHotkey: { onPress in GlobalHotkey(onPress: onPress) },
            makeRealtime: { RealtimeClient(api: api) },
            interactiveCapture: { await interactive.capture() },
            startScrollingCapture: { scrolling.start() },
            startTimers: true))
        modelRef.value = model
        // Start Sparkle at launch, as before, so scheduled update checks run.
        _ = model.updater
        return model
    }
}

/// A weak reference for closures made before the object they point to.
@MainActor
final class WeakRef<T: AnyObject> {
    weak var value: T?
}
