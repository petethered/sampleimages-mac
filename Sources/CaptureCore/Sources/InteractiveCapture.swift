import Foundation

public protocol ProcessRunning: Sendable {
    /// Runs the program and returns its exit status.
    func run(_ path: String, _ args: [String]) async -> Int32
}

/// Runs a program and waits for it without blocking a thread.
public struct ProcessRunner: ProcessRunning {
    public init() {}

    public func run(_ path: String, _ args: [String]) async -> Int32 {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(returning: -1) }
        }
    }
}

/// Control-Shift-4: macOS's own crosshair (`screencapture -i`), saved into the app's cache,
/// never to the clipboard or the user's screenshot folder.
public struct InteractiveCapture: Sendable {
    public static let tool = "/usr/sbin/screencapture"

    private let runner: ProcessRunning
    private let cacheDir: URL

    public init(runner: ProcessRunning = ProcessRunner(), cacheDir: URL) {
        self.runner = runner
        self.cacheDir = cacheDir
    }

    /// The captured PNG, or nil when the user pressed Esc (or capture failed).
    public func capture() async -> URL? {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let out = cacheDir.appending(path: "\(UUID().uuidString).png")
        _ = await runner.run(Self.tool, ["-i", out.path])
        let size = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else {
            try? FileManager.default.removeItem(at: out)
            return nil
        }
        return out
    }
}
