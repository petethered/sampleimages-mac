import AppKit
import UniformTypeIdentifiers
import os
import CaptureCore

/// Watches the clipboard for new images (the main capture source: on the developer's Mac,
/// Cmd-Shift-4 copies instead of saving a file).
@MainActor
public final class PasteboardWatcher {
    nonisolated public static let interval: TimeInterval = 0.3
    /// Image files bigger than this are ignored rather than read into memory.
    nonisolated public static let maxFileBytes = 200 * 1024 * 1024

    private let pasteboard: NSPasteboard
    private let settings: AppSettings
    private let frontmost: () -> NSRunningApplication?
    private let onImage: (Data) -> Void
    private var lastChangeCount: Int
    private var ignored: Set<Int> = []
    private var timer: Timer?
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "pasteboard")

    /// `onImage` gets the image bytes.
    public init(pasteboard: NSPasteboard = .general, settings: AppSettings,
                frontmost: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
                onImage: @escaping (Data) -> Void) {
        self.pasteboard = pasteboard
        self.settings = settings
        self.frontmost = frontmost
        self.onImage = onImage
        // Whatever is on the clipboard at launch isn't new.
        lastChangeCount = pasteboard.changeCount
    }

    public func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            // Added to RunLoop.main below, so it fires on the main thread.
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// The change count of a write the app made itself, so it isn't captured.
    public func ignore(changeCount: Int) {
        ignored.insert(changeCount)
    }

    func poll() {
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        if ignored.remove(count) != nil { return }
        ignored = ignored.filter { $0 > count }
        guard !settings.paused else { return }

        let types = pasteboard.types?.map(\.rawValue) ?? []
        // Check the do-not-record markers before reading anything else, file URLs included.
        guard !types.contains(where: PasteboardFilter.doNotRecord.contains) else { return }
        let files = fileURLs()
        let app = frontmost()?.bundleIdentifier
        let decision = PasteboardFilter.decide(types: types, fileURLTypes: files.map(Self.type(of:)),
                                               frontmostBundleID: app, excluded: settings.excludedBundleIDs)
        guard case .accept(let type) = decision else { return }
        if type == .fileURL {
            guard let file = files.first else { return }
            // A copied file can be large: read it off the main thread.
            Task { [onImage] in
                guard let data = await Task.detached(priority: .userInitiated, operation: { Self.readFile(file) }).value,
                      !data.isEmpty else { return }
                onImage(data)
            }
            return
        }
        guard let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)), !data.isEmpty else { return }
        log.info("clipboard image (\(type.identifier, privacy: .public), \(data.count, privacy: .public) bytes)")
        onImage(data)
    }

    private func fileURLs() -> [URL] {
        guard pasteboard.types?.contains(.fileURL) == true else { return [] }
        return pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    nonisolated private static func type(of url: URL) -> UTType {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension) ?? .data
    }

    nonisolated private static func readFile(_ url: URL) -> Data? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxFileBytes else { return nil }
        return try? Data(contentsOf: url)
    }
}
