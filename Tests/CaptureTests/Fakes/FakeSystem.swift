import Foundation
@testable import Capture
@testable import CaptureCore
import CaptureTestSupport

/// The Mac around the app model: front app, URLs opened, login item, wake, screenshot settings.
@MainActor
final class FakeSystem: SystemServices {
    var front: FrontApp?
    var opened: [URL] = []
    var screenCaptureAllowed = true
    var launchAtLogin = false
    var computerName = "Test Mac"
    var wake: (@MainActor () -> Void)?
    var screenshots = ScreenshotSettings.read(screencapture: ["location": NSTemporaryDirectory(), "target": "file"],
                                              symbolicHotkeys: [:], home: URL(fileURLWithPath: NSTemporaryDirectory()))

    func frontApp() -> FrontApp? { front }
    func open(_ url: URL) { opened.append(url) }
    func appURL(bundleID: String) -> URL? { nil }
    func onWake(_ handler: @escaping @MainActor () -> Void) { wake = handler }
    func screenshotSettings() -> ScreenshotSettings { screenshots }
}
