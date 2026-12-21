import Darwin
import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

struct FolderWatcherTests {
    /// Waits up to `seconds` for `condition`.
    private func waitFor(_ seconds: Double = 3, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    private func watch(_ dir: URL, since: Date = Date().addingTimeInterval(-1)) -> (FolderWatcher, Locked<[URL]>) {
        let seen = Locked<[URL]>([])
        let w = FolderWatcher(directory: dir, since: since, settle: 0.1) { url in seen.mutate { $0.append(url) } }
        w.start()
        return (w, seen)
    }

    @Test func startReportsAMissingFolder() {
        let w = FolderWatcher(directory: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), since: Date()) { _ in }
        #expect(w.start() == false)
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let ok = FolderWatcher(directory: dir, since: Date()) { _ in }
        #expect(ok.start() == true)
        ok.stop()
    }

    @Test func emitsScreenshotByName() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let (w, seen) = watch(dir); defer { w.stop() }
        let file = dir.appending(path: "Screenshot 2026-12-14 at 9.57.12 AM.png")
        try Data("png".utf8).write(to: file)
        #expect(await waitFor { seen.get().count == 1 })
        #expect(seen.get().first?.lastPathComponent == file.lastPathComponent)
    }

    @Test func emitsByXattr() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let (w, seen) = watch(dir); defer { w.stop() }
        let file = dir.appending(path: "anything.png")
        try Data("png".utf8).write(to: file)
        let value: [UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74] // any value: presence is what counts
        _ = file.path.withCString { setxattr($0, FolderWatcher.screenCaptureXattr, value, value.count, 0, 0) }
        try Data("png!".utf8).write(to: dir.appending(path: "nudge.txt"))
        #expect(await waitFor { seen.get().contains { $0.lastPathComponent == "anything.png" } })
    }

    @Test func ignoresOtherFiles() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let (w, seen) = watch(dir); defer { w.stop() }
        try Data("x".utf8).write(to: dir.appending(path: "notes.txt"))
        try Data("x".utf8).write(to: dir.appending(path: "photo.png"))
        try Data("x".utf8).write(to: dir.appending(path: "Screenshot 2026.pdf"))
        try? await Task.sleep(for: .milliseconds(600))
        #expect(seen.get().isEmpty)
    }

    @Test func ignoresFilesOlderThanSince() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        try Data("old".utf8).write(to: dir.appending(path: "Screen Shot 2020-01-01 at 1.00.00 PM.png"))
        try? await Task.sleep(for: .milliseconds(1100))
        let (w, seen) = watch(dir, since: Date()); defer { w.stop() }
        try Data("new".utf8).write(to: dir.appending(path: "Screenshot 2026-12-14 at 9.00.00 AM.png"))
        #expect(await waitFor { seen.get().count == 1 })
        try? await Task.sleep(for: .milliseconds(400))
        #expect(seen.get().map(\.lastPathComponent) == ["Screenshot 2026-12-14 at 9.00.00 AM.png"])
    }

    @Test func waitsForStableSize() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let (w, seen) = watch(dir); defer { w.stop() }
        let file = dir.appending(path: "Screenshot 2026-12-14 at 9.57.12 AM.png")
        try Data("a".utf8).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(80))
            try handle.seekToEnd(); try handle.write(contentsOf: Data("more".utf8))
        }
        try handle.close()
        #expect(await waitFor { seen.get().count == 1 })
        try? await Task.sleep(for: .milliseconds(500))
        #expect(seen.get().count == 1)
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int
        #expect(size == 21)
    }

    @Test func neverModifiesFile() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let (w, seen) = watch(dir); defer { w.stop() }
        let file = dir.appending(path: "Screenshot 2026-12-14 at 9.57.12 AM.png")
        try Data("png bytes".utf8).write(to: file)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(await waitFor { seen.get().count == 1 })
        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(after[.modificationDate] as? Date == before[.modificationDate] as? Date)
        #expect(after[.size] as? Int == before[.size] as? Int)
        #expect(after[.systemFileNumber] as? Int == before[.systemFileNumber] as? Int)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
