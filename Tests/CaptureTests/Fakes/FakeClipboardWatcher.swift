import Foundation
@testable import Capture
@testable import CaptureCore
import CaptureTestSupport

@MainActor
final class FakeClipboardWatcher: ClipboardWatching {
    var started = false
    /// What the model asked to be told about each new image: call it to "copy" one.
    let onImage: (Data) -> Void
    init(onImage: @escaping (Data) -> Void) { self.onImage = onImage }
    func start() { started = true }
}
