import Foundation
@testable import CaptureCore

extension RemoteCapture {
    public static func sample(id: String = "7fKq2ZxN9mWb4RtY", token: String = "abc", shared: Bool = false) -> RemoteCapture {
        let share = "https://capture.sampleimages.com/i/\(id).png"
        let priv = "\(share)?t=\(token)"
        return RemoteCapture(publicId: id, url: shared ? share : priv, shareUrl: share, privateUrl: priv, shared: shared, createdAt: 1_797_273_334)
    }
}

extension CaptureRecord {
    public static func sample(id: UUID = UUID(), createdAt: Date = Date(), status: UploadStatus = .queued,
                       pixelHash: String = UUID().uuidString, kind: CaptureKind = .screenshot,
                       source: CaptureSource = .clipboard, ocr: String = "", tags: [String] = [],
                       app: String? = "Terminal", window: String? = nil, url: String? = nil) -> CaptureRecord {
        CaptureRecord(id: id, createdAt: createdAt, kind: kind, source: source,
                      meta: CaptureMeta(kind: kind, createdAt: Int(createdAt.timeIntervalSince1970), app: app,
                                        window: window, url: url, ocr: ocr, tags: tags, filename: nil),
                      pixelHash: pixelHash, imageFile: "\(id.uuidString).png", thumbFile: "\(id.uuidString).jpg",
                      mime: "image/png", status: status)
    }
}

/// A fresh temporary directory, removed by the caller.
public func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "capture-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
