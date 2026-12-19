import Darwin
import Foundation
import os

/// Watches the screenshot folder for new screenshots. It only ever reads: files are never
/// moved, renamed, modified or deleted.
/// Safe to share because all its mutable state is touched only on its own serial `queue`.
public final class FolderWatcher: @unchecked Sendable {
    public static let screenCaptureXattr = "com.apple.metadata:kMDItemIsScreenCapture"
    // A constant pattern: try! can only fail if this literal is edited wrong, which the tests catch.
    static let namePattern = try! NSRegularExpression(pattern: #"^(Screenshot|Screen Shot) .+\.(png|jpe?g|heic|tiff?)$"#,
                                                      options: [.caseInsensitive])

    private let directory: URL
    private let since: Date
    private let settle: TimeInterval
    private let onFile: @Sendable (URL) -> Void
    private let queue = DispatchQueue(label: "com.meezer.capturesampleimages.folder")
    private var source: DispatchSourceFileSystemObject?
    private var seen: Set<String> = []
    /// Files waiting for their size to settle: last size and how many checks it held.
    private var pending: [String: (size: Int, stable: Int)] = [:]
    private var checking = false
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "folder")

    /// Files created before `since` are ignored. `settle` is the size-check interval.
    public init(directory: URL, since: Date, settle: TimeInterval = 0.5, onFile: @escaping @Sendable (URL) -> Void) {
        self.directory = directory
        self.since = since
        self.settle = settle
        self.onFile = onFile
    }

    /// Starts watching. False when the folder can't be opened (missing, unmounted, no access),
    /// so the caller can try again later instead of believing it's watching.
    @discardableResult
    public func start() -> Bool {
        queue.sync { [self] in
            if source != nil { return true }
            // O_EVTONLY: a notification-only handle, which doesn't count as opening the folder.
            let fd = open(directory.path, O_EVTONLY)
            guard fd >= 0 else {
                log.error("can't watch the screenshot folder (errno \(errno, privacy: .public))")
                return false
            }
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .attrib], queue: queue)
            src.setEventHandler { [weak self] in self?.scan() }
            src.setCancelHandler { close(fd) }
            source = src
            src.resume()
            queue.async { [weak self] in self?.scan() }
            return true
        }
    }

    public func stop() {
        queue.sync {
            source?.cancel()
            source = nil
            pending.removeAll()
        }
    }

    /// Lists new screenshot files and starts watching their size.
    private func scan() {
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey, .fileSizeKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return }
        for url in items where !seen.contains(url.path) && pending[url.path] == nil {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let created = values.creationDate, created >= since, Self.isScreenshot(url) else { continue }
            pending[url.path] = (values.fileSize ?? -1, 0)
        }
        scheduleCheck()
    }

    private func scheduleCheck() {
        guard !pending.isEmpty, !checking else { return }
        checking = true
        queue.asyncAfter(deadline: .now() + settle) { [weak self] in self?.checkSizes() }
    }

    /// Emits each pending file once its size has held across two checks.
    private func checkSizes() {
        checking = false
        guard source != nil else { return }
        for (path, state) in pending {
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? -1
            if size < 0 {
                pending[path] = nil
            } else if size == state.size {
                if state.stable + 1 >= 2 {
                    pending[path] = nil
                    seen.insert(path)
                    onFile(URL(fileURLWithPath: path))
                } else {
                    pending[path] = (size, state.stable + 1)
                }
            } else {
                pending[path] = (size, 0)
            }
        }
        scheduleCheck()
    }

    /// macOS marks screenshots with an extended attribute; older or renamed ones fall back to the name.
    static func isScreenshot(_ url: URL) -> Bool {
        let hasXattr = url.path.withCString { getxattr($0, screenCaptureXattr, nil, 0, 0, 0) } >= 0
        if hasXattr { return true }
        let name = url.lastPathComponent
        return namePattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }
}
