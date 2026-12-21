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
