import Foundation

/// One image from a drop: its bytes, its file name if it had one, and the web address it
/// came from when it was dragged out of a browser (kept as the capture's `url` context).
public struct DroppedImage: Sendable, Equatable {
    public var data: Data
    public var filename: String?
    public var sourceURL: String?

    public init(data: Data, filename: String?, sourceURL: String?) {
        self.data = data; self.filename = filename; self.sourceURL = sourceURL
    }
}
