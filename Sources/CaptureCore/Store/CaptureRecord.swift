import Foundation

/// Where a capture came from on the Mac.
public enum CaptureSource: String, Codable, Sendable {
    case clipboard, folder, hotkey
    /// Made on another device (another Mac, or the web), and downloaded here over the realtime channel.
    case remote
    /// Dropped on the menu-bar icon or the open menu.
    case dropped
}

public enum UploadStatus: Codable, Sendable, Equatable {
    case queued
    case uploading
    case uploaded
    /// Won't upload without the user's help (too large, wrong type). The message says why.
    case failed(String)
    /// Waiting on the account, e.g. an unverified email. Rechecked every 5 minutes.
    case held(String)
}

/// One capture as the Mac keeps it: the local files, the context, and the upload state.
public struct CaptureRecord: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var createdAt: Date
    public var kind: CaptureKind
    public var source: CaptureSource
    public var meta: CaptureMeta
    public var pixelHash: String
    /// File names inside the store's `images/` and `thumbs/` folders.
    public var imageFile: String
    public var thumbFile: String
    public var mime: String
    public var status: UploadStatus
    public var remote: RemoteCapture?
    /// When `remote`'s links were last fetched from the API.
    public var remoteFetchedAt: Date?
    /// Hotkey captures only: copy the link if the upload finishes by this time (`.distantFuture`: no deadline).
    public var copyURLWhenUploadedBy: Date?
    /// `LinkCopy.whenUploaded` only: the clipboard's change count when the user finished. The link
    /// is copied when the upload finishes, unless something else was copied since.
    public var copyUnlessClipboardChangedFrom: Int?

    public init(id: UUID, createdAt: Date, kind: CaptureKind, source: CaptureSource, meta: CaptureMeta,
                pixelHash: String, imageFile: String, thumbFile: String, mime: String, status: UploadStatus,
                remote: RemoteCapture? = nil, remoteFetchedAt: Date? = nil, copyURLWhenUploadedBy: Date? = nil,
                copyUnlessClipboardChangedFrom: Int? = nil) {
        self.id = id; self.createdAt = createdAt; self.kind = kind; self.source = source; self.meta = meta
        self.pixelHash = pixelHash; self.imageFile = imageFile; self.thumbFile = thumbFile; self.mime = mime
        self.status = status; self.remote = remote; self.remoteFetchedAt = remoteFetchedAt
        self.copyURLWhenUploadedBy = copyURLWhenUploadedBy
        self.copyUnlessClipboardChangedFrom = copyUnlessClipboardChangedFrom
    }

    /// Still owed an upload attempt (or waiting on one), so it must not be pruned.
    public var isPending: Bool {
        switch status {
        case .queued, .uploading, .held: true
        case .uploaded, .failed: false
        }
    }
}
