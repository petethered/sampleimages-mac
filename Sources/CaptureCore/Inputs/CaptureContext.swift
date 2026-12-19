import AppKit
import CoreGraphics
import Foundation

/// Where a capture came from: the frontmost app, its window title and, for browsers, the page.
public struct CaptureContext: Sendable, Equatable {
    public var app: String?
    public var bundleID: String?
    public var window: String?
    public var url: String?

    public init(app: String?, bundleID: String?, window: String?, url: String?) {
        self.app = app; self.bundleID = bundleID; self.window = window; self.url = url
    }
}

/// The frontmost app, as plain values that can cross into async work.
public struct FrontApp: Sendable, Equatable {
    public var name: String?
    public var bundleID: String?
    public var pid: pid_t
    /// The window the capture came from, when it's known (a scrolling capture's area);
    /// otherwise the app's frontmost window is used.
    public var windowTitle: String?

    public init(name: String?, bundleID: String?, pid: pid_t, windowTitle: String? = nil) {
        self.name = name; self.bundleID = bundleID; self.pid = pid; self.windowTitle = windowTitle
    }

    @MainActor
    public init(_ app: NSRunningApplication) {
        self.init(name: app.localizedName, bundleID: app.bundleIdentifier, pid: app.processIdentifier)
    }
}

public protocol ScriptRunning: Sendable {
    /// Runs AppleScript `source` and returns its trimmed output, or nil on error or timeout.
    func run(_ source: String, timeout: Duration) async -> String?
}

/// Runs AppleScript through `/usr/bin/osascript` in a child process, so a browser that
/// has stopped responding can't hang the app; the process is killed at the timeout.
public struct OsascriptRunner: ScriptRunning {
    public init() {}

    public func run(_ source: String, timeout: Duration) async -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        let finished = OneShot()
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            process.terminationHandler = { p in
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if finished.fire() { continuation.resume(returning: p.terminationStatus == 0 ? text : nil) }
            }
            do {
                try process.run()
            } catch {
                if finished.fire() { continuation.resume(returning: nil) }
                return
            }
            Task {
                try? await Task.sleep(for: timeout)
                if finished.fire() {
                    process.terminate()
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

/// True the first time `fire()` is called, false after: makes sure a continuation resumes once.
/// Safe to share because `fired` is only read and written under `lock`.
final class OneShot: @unchecked Sendable {
    private var fired = false
    private let lock = NSLock()
    func fire() -> Bool { lock.withLock { if fired { return false }; fired = true; return true } }
}

/// Records the frontmost app, its window title and, in Safari and Chrome-family browsers,
/// the page address.
public struct ContextProvider: Sendable {
    public static let chromeFamily: Set<String> = [
        "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
    ]

    private let scripts: ScriptRunning
    private let windowTitle: @Sendable (pid_t) -> String?
    private let timeout: Duration

    public init(scripts: ScriptRunning = OsascriptRunner(),
                windowTitle: @escaping @Sendable (pid_t) -> String? = ContextProvider.cgWindowTitle,
                timeout: Duration = .seconds(2)) {
        self.scripts = scripts
        self.windowTitle = windowTitle
        self.timeout = timeout
    }

    public func context(for app: FrontApp?) async -> CaptureContext {
        guard let app else { return CaptureContext(app: nil, bundleID: nil, window: nil, url: nil) }
        var url: String?
        if let id = app.bundleID, let script = Self.browserScript(bundleID: id) {
            url = await withTimeout { await scripts.run(script, timeout: timeout) }.flatMap(Self.webURL)
        }
        return CaptureContext(app: app.name, bundleID: app.bundleID, window: app.windowTitle ?? windowTitle(app.pid), url: url)
    }

    public static func browserScript(bundleID: String) -> String? {
        if bundleID == "com.apple.Safari" {
            return #"tell application id "com.apple.Safari" to return URL of front document"#
        }
        if chromeFamily.contains(bundleID) {
            return #"tell application id "\#(bundleID)" to return URL of active tab of front window"#
        }
        return nil
    }

    /// The title of the app's frontmost normal window. macOS only shares window titles with
    /// apps that have Screen Recording permission; without it this is nil.
    public static func cgWindowTitle(pid: pid_t) -> String? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        return windows.first { w in
            (w[kCGWindowOwnerPID as String] as? pid_t) == pid
                && (w[kCGWindowLayer as String] as? Int) == 0
                && !((w[kCGWindowName as String] as? String) ?? "").isEmpty
        }?[kCGWindowName as String] as? String
    }

    /// The frontmost normal window (layer 0) containing `point`, in CGWindowList's top-left global
    /// coordinates, from a front-to-back window list. Skips `excludingPID` (this app's own windows).
    public static func windowUnder(_ point: CGPoint, in windows: [[String: Any]], excludingPID: pid_t) -> (pid: pid_t, title: String?)? {
        for w in windows {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPID,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict), bounds.contains(point) else { continue }
            let title = (w[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return (pid, title)
        }
        return nil
    }

    /// Keeps only http(s) addresses ("missing value" and other script output are dropped).
    static func webURL(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return trimmed
    }

    /// Returns `body`'s result, or nil once the timeout passes, without waiting for `body` to
    /// finish (a task group would wait for a child that ignores cancellation).
    private func withTimeout(_ body: @escaping @Sendable () async -> String?) async -> String? {
        let once = OneShot()
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let work = Task {
                let result = await body()
                if once.fire() { continuation.resume(returning: result) }
            }
            Task { [timeout] in
                try? await Task.sleep(for: timeout)
                if once.fire() {
                    work.cancel()
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
