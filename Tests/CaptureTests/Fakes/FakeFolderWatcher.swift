import Foundation
@testable import Capture
@testable import CaptureCore
import CaptureTestSupport

final class FakeFolderWatcher: FolderWatching {
    var started = false
    var stopped = false
    func start() -> Bool { started = true; return true }
    func stop() { stopped = true }
}
