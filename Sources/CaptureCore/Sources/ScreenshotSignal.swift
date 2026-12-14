import AppKit

/// Tells a screenshot copied with Cmd-Shift-4 apart from any other copied image: macOS's
/// screenshot UI (`com.apple.screencaptureui`) is running, or quit moments ago.
@MainActor
public final class ScreenshotSignal {
    nonisolated public static let bundleID = "com.apple.screencaptureui"
    nonisolated public static let window: TimeInterval = 2

    private let isRunning: () -> Bool
    private var lastTerminated: Date?
    private var observer: NSObjectProtocol?

    public init(isRunning: @escaping () -> Bool = {
        !NSRunningApplication.runningApplications(withBundleIdentifier: ScreenshotSignal.bundleID).isEmpty
    }, observe: Bool = true) {
        self.isRunning = isRunning
        guard observe else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.bundleID else { return }
            MainActor.assumeIsolated { self?.noteTerminated(at: Date()) }
        }
    }

    func noteTerminated(at date: Date) {
        lastTerminated = date
    }

    public func recentlyActive(now: Date = Date()) -> Bool {
        if isRunning() { return true }
        guard let lastTerminated else { return false }
        return now.timeIntervalSince(lastTerminated) <= Self.window
    }
}
