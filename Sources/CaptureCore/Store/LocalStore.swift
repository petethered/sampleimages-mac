import Foundation
import os

/// The recent captures on disk: `records.json` plus the image and thumbnail files.
/// Keeps the newest 50, and never drops one that still has to upload.
public actor LocalStore {
    public static let keep = 50
    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Capture")
    }

    private let root: URL
    private var all: [CaptureRecord]
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "store")

    /// The folders are the user's alone: the records hold OCR text, window titles and page addresses.
    private static var privateFolder: [FileAttributeKey: Any] { [.posixPermissions: 0o700] }
    private static var privateFile: [FileAttributeKey: Any] { [.posixPermissions: 0o600] }

    public init(root: URL = LocalStore.defaultRoot) {
        self.root = root
        let fm = FileManager.default
        for dir in ["images", "thumbs"] {
            try? fm.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true,
                                    attributes: Self.privateFolder)
        }
        // Folders made by earlier versions get the same permissions.
        for folder in [root, root.appending(path: "images"), root.appending(path: "thumbs")] {
            try? fm.setAttributes(Self.privateFolder, ofItemAtPath: folder.path)
        }
        let recordsURL = root.appending(path: "records.json")
        var loaded: [CaptureRecord] = []
        if let data = try? Data(contentsOf: recordsURL) {
            if let decoded = try? JSONDecoder().decode([CaptureRecord].self, from: data) {
                loaded = decoded
            } else {
                // Unreadable (damaged, or written by a newer version): set it aside rather than
                // let the next save overwrite it and orphan every image it points to.
                let aside = root.appending(path: "records.json.bad")
                try? fm.removeItem(at: aside)
                try? fm.moveItem(at: recordsURL, to: aside)
                Logger(subsystem: "com.meezer.capturesampleimages", category: "store")
                    .error("records.json couldn't be read; set aside as records.json.bad")
            }
        }
        // An upload cut off by a quit or crash starts again.
        all = loaded.map { r in
            var r = r
            if r.status == .uploading { r.status = .queued }
            return r
        }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Newest first.
    public func records() -> [CaptureRecord] { all }

    public func record(id: UUID) -> CaptureRecord? { all.first { $0.id == id } }

    public func record(withPixelHash hash: String) -> CaptureRecord? { all.first { $0.pixelHash == hash } }

    /// Saves the new record, then deletes the files of any it pushed out. If anything fails,
    /// nothing changes: the new files are removed and the list stays as it was.
    public func add(_ record: CaptureRecord, image: Data, thumb: Data) throws {
        do {
            try write(image, to: imageURL(for: record))
            try write(thumb, to: thumbURL(for: record))
            let before = all
            var next = all + [record]
            next.sort { $0.createdAt > $1.createdAt }
            let (kept, dropped) = Self.pruned(next)
            all = kept
            do { try save() } catch { all = before; throw error }
            dropped.forEach(deleteFiles)
        } catch {
            deleteFiles(of: record)
            throw error
        }
    }

    /// Applies `change` to the record with `id` and saves. Returns the updated record, or nil if it's gone.
    @discardableResult
    public func update(_ id: UUID, _ change: @Sendable (inout CaptureRecord) -> Void) throws -> CaptureRecord? {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return nil }
        let before = all[i]
        change(&all[i])
        do { try save() } catch { all[i] = before; throw error }
        return all[i]
    }

    /// Forgets a capture and deletes its two files from the store (never anything outside it).
    public func remove(_ id: UUID) throws {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        let record = all.remove(at: i)
        do { try save() } catch { all.insert(record, at: i); throw error }
        deleteFiles(of: record)
    }

    nonisolated public func imageURL(for record: CaptureRecord) -> URL { root.appending(path: "images/\(record.imageFile)") }
    nonisolated public func thumbURL(for record: CaptureRecord) -> URL { root.appending(path: "thumbs/\(record.thumbFile)") }

    /// The newest `keep`, plus any older one that still has to upload; and the rest.
    private static func pruned(_ records: [CaptureRecord]) -> (kept: [CaptureRecord], dropped: [CaptureRecord]) {
        var kept: [CaptureRecord] = [], dropped: [CaptureRecord] = []
        for (i, r) in records.enumerated() {
            if i < keep || r.isPending { kept.append(r) } else { dropped.append(r) }
        }
        return (kept, dropped)
    }

    private func deleteFiles(of record: CaptureRecord) {
        try? FileManager.default.removeItem(at: imageURL(for: record))
        try? FileManager.default.removeItem(at: thumbURL(for: record))
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes(Self.privateFile, ofItemAtPath: url.path)
    }

    private func save() throws {
        do {
            let data = try JSONEncoder().encode(all)
            try write(data, to: root.appending(path: "records.json"))
        } catch {
            log.error("saving records failed: \(LogText.describe(error), privacy: .public)")
            throw error
        }
    }
}
