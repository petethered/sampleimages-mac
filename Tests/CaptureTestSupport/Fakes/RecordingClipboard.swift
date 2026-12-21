import Foundation
import CaptureCore

/// A clipboard that records what the app writes, standing in for the pasteboard in engine
/// tests. `ClipboardWriterTests` covers the real pasteboard: the self-type marker and the
/// change count.
@MainActor
public final class RecordingClipboard: ClipboardWriting {
    public enum Write: Equatable { case image(Data), string(String) }

    public private(set) var writes: [Write] = []
    /// Bumps on every write, by the app or by the user.
    public private(set) var changeCount = 0
    /// The last string on the clipboard; nil after an image or a clear.
    public private(set) var string: String?
    /// The last image on the clipboard; nil after a string or a clear.
    public private(set) var png: Data?

    public init() {}

    public func copyImage(_ png: Data) {
        writes.append(.image(png))
        set(string: nil, png: png)
    }

    public func copyString(_ string: String) {
        writes.append(.string(string))
        set(string: string, png: nil)
    }

    /// Something else wrote the clipboard (the user copied).
    public func userCopied(_ string: String) { set(string: string, png: nil) }

    /// Something else emptied the clipboard.
    public func userCleared() { set(string: nil, png: nil) }

    private func set(string: String?, png: Data?) {
        self.string = string
        self.png = png
        changeCount += 1
    }
}
