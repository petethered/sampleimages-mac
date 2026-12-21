import Foundation

/// Writes the clipboard for the copy buttons and hotkey links. `ClipboardWriter` writes the
/// real pasteboard; tests record the writes.
@MainActor
public protocol ClipboardWriting: AnyObject {
    /// Bumps on every clipboard write, by anyone.
    var changeCount: Int { get }
    func copyImage(_ png: Data)
    func copyString(_ string: String)
}
