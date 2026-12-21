import AppKit
import CaptureCore
import CapturePlatform
import ServiceManagement
import SystemConfiguration
import os

/// What the app model asks of the Mac itself. `LiveSystem` is the real one; tests use a fake.
@MainActor
protocol SystemServices: AnyObject {
    /// The app in front, as a capture's context.
    func frontApp() -> FrontApp?
    func open(_ url: URL)
    /// Where an installed app is, for its name in the excluded-apps list.
    func appURL(bundleID: String) -> URL?
    /// Whether Screen Recording is allowed (asked after a Control-Shift-4 that gave nothing).
    var screenCaptureAllowed: Bool { get }
    /// Launch at login; a failure to change it is logged, and the old value stays.
    var launchAtLogin: Bool { get set }
    var computerName: String { get }
    /// Runs `handler` each time the Mac wakes from sleep.
    func onWake(_ handler: @escaping @MainActor () -> Void)
    func screenshotSettings() -> ScreenshotSettings
}

/// Watches the screenshot folder. `FolderWatcher` conforms.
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

@MainActor
final class LiveSystem: SystemServices {
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "app")

    func frontApp() -> FrontApp? {
        NSWorkspace.shared.frontmostApplication.map(FrontApp.init)
    }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    func appURL(bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    var screenCaptureAllowed: Bool { CGPreflightScreenCaptureAccess() }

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

    var computerName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }

    func onWake(_ handler: @escaping @MainActor () -> Void) {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            // queue: .main delivers on the main thread.
            MainActor.assumeIsolated { handler() }
        }
    }

    func screenshotSettings() -> ScreenshotSettings { ScreenshotSettings.current() }
}
