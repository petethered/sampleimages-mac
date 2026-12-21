import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

/// Pretends to be screencapture: records arguments and optionally writes the output file.
final class FakeProcess: ProcessRunning, @unchecked Sendable {
    let calls = Locked<[(String, [String])]>([])
    let writes: Data?
    init(writes: Data?) { self.writes = writes }
    func run(_ path: String, _ args: [String]) async -> Int32 {
        calls.mutate { $0.append((path, args)) }
        if let writes, let out = args.last { try? writes.write(to: URL(fileURLWithPath: out)) }
        return writes == nil ? 1 : 0
    }
}

struct InteractiveCaptureTests {
    @Test func captureReturnsFile() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = try #require(await InteractiveCapture(runner: FakeProcess(writes: Data("png".utf8)), cacheDir: dir).capture())
        #expect(try Data(contentsOf: url) == Data("png".utf8))
    }

    @Test func captureCancelled() async {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await InteractiveCapture(runner: FakeProcess(writes: nil), cacheDir: dir).capture() == nil)
    }

    @Test func emptyFileCountsAsCancelled() async {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await InteractiveCapture(runner: FakeProcess(writes: Data()), cacheDir: dir).capture() == nil)
    }

    @Test func captureArgs() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let runner = FakeProcess(writes: Data("png".utf8))
        _ = await InteractiveCapture(runner: runner, cacheDir: dir).capture()
        let (path, args) = try #require(runner.calls.get().first)
        #expect(path == "/usr/sbin/screencapture")
        #expect(args.count == 2 && args[0] == "-i")
        #expect(args[1].hasPrefix(dir.path + "/"))
        #expect(args[1].hasSuffix(".png"))
    }

    @Test func createsCacheDir() async {
        let dir = tempDir().appending(path: "nested/cache"); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await InteractiveCapture(runner: FakeProcess(writes: Data("x".utf8)), cacheDir: dir).capture() != nil)
    }
}
