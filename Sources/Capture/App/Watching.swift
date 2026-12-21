import CaptureCore
import CapturePlatform

/// Watches the screenshot folder. `FolderWatcher` conforms. Not main-actor: it reports new
/// files from its own queue, through a `@Sendable` callback.
protocol FolderWatching: AnyObject {
    func start() -> Bool
    func stop()
}

extension FolderWatcher: FolderWatching {}

/// Watches the clipboard. `PasteboardWatcher` conforms.
@MainActor
protocol ClipboardWatching: AnyObject {
    func start()
}

extension PasteboardWatcher: ClipboardWatching {}
