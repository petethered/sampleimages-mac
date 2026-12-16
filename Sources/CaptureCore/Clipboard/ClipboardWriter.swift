import AppKit

/// Writes to the clipboard, marking every write as the app's own so the watcher skips it.
@MainActor
public final class ClipboardWriter {
    nonisolated public static let selfTypeIdentifier = "com.meezer.capturesampleimages.self"
    nonisolated public static let selfType = NSPasteboard.PasteboardType(selfTypeIdentifier)

    private let pasteboard: NSPasteboard
    private let onWrite: (Int) -> Void

    /// `onWrite` gets the change count of each write; it feeds `PasteboardWatcher.ignore`.
    public init(pasteboard: NSPasteboard = .general, onWrite: @escaping (Int) -> Void) {
        self.pasteboard = pasteboard
        self.onWrite = onWrite
    }

    /// Bumps on every clipboard write, by anyone.
    public var changeCount: Int { pasteboard.changeCount }

    public func copyImage(_ png: Data) {
        write { $0.setData(png, forType: .png) }
    }

    public func copyString(_ string: String) {
        write { $0.setString(string, forType: .string) }
    }

    private func write(_ body: (NSPasteboard) -> Void) {
        pasteboard.clearContents()
        body(pasteboard)
        pasteboard.setData(Data(), forType: Self.selfType)
        onWrite(pasteboard.changeCount)
    }
}
