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

    public init(root: URL = LocalStore.defaultRoot) {
        self.root = root
        let fm = FileManager.default
        for dir in ["images", "thumbs"] {
            try? fm.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true)
        }
        let loaded = (try? Data(contentsOf: root.appending(path: "records.json")))
            .flatMap { try? JSONDecoder().decode([CaptureRecord].self, from: $0) } ?? []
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

    public func add(_ record: CaptureRecord, image: Data, thumb: Data) throws {
        try image.write(to: imageURL(for: record), options: .atomic)
        try thumb.write(to: thumbURL(for: record), options: .atomic)
        all.append(record)
        all.sort { $0.createdAt > $1.createdAt }
        prune()
        try save()
    }

    /// Applies `change` to the record with `id` and saves. Returns the updated record, or nil if it's gone.
    @discardableResult
    public func update(_ id: UUID, _ change: @Sendable (inout CaptureRecord) -> Void) throws -> CaptureRecord? {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return nil }
        change(&all[i])
        try save()
        return all[i]
    }

    /// Forgets a capture and deletes its two files from the store (never anything outside it).
    public func remove(_ id: UUID) throws {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        let record = all.remove(at: i)
        try? FileManager.default.removeItem(at: imageURL(for: record))
        try? FileManager.default.removeItem(at: thumbURL(for: record))
        try save()
    }

    nonisolated public func imageURL(for record: CaptureRecord) -> URL { root.appending(path: "images/\(record.imageFile)") }
    nonisolated public func thumbURL(for record: CaptureRecord) -> URL { root.appending(path: "thumbs/\(record.thumbFile)") }

    private func prune() {
        var kept: [CaptureRecord] = []
        for (i, r) in all.enumerated() {
            if i < Self.keep || r.isPending {
                kept.append(r)
            } else {
                try? FileManager.default.removeItem(at: imageURL(for: r))
                try? FileManager.default.removeItem(at: thumbURL(for: r))
            }
        }
        all = kept
    }

    private func save() throws {
        do {
            let data = try JSONEncoder().encode(all)
            try data.write(to: root.appending(path: "records.json"), options: .atomic)
        } catch {
            log.error("saving records failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}
