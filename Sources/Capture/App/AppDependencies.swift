import CaptureCore
import Foundation

/// Everything the app model is built from. `AppModel.live()` makes the real set; tests make
/// one from fakes.
struct AppDependencies {
    let settings: AppSettings
    let tokens: TokenStoring
    let api: CaptureAPI
    let store: LocalStore
    let queue: UploadQueue
    let engine: CaptureEngine
    let system: SystemServices
    /// A clipboard watcher that hands each new image to the closure.
    let makeClipboardWatcher: (@escaping (Data) -> Void) -> ClipboardWatching
    /// A folder watcher for (folder, files newer than, each new file).
    let makeFolderWatcher: (URL, Date, @escaping @Sendable (URL) -> Void) -> FolderWatching
    /// A global shortcut that runs the closure when pressed.
    let makeHotkey: (@escaping () -> Void) -> GlobalHotkeyRegistering
    let makeRealtime: () -> RealtimeListening
    /// Control-Shift-4's area capture: the file it saved, or nil if cancelled or refused.
    let interactiveCapture: () async -> URL?
    let startScrollingCapture: () -> Void
    /// False in tests: no 60 s folder refresh timer.
    let startTimers: Bool
}
