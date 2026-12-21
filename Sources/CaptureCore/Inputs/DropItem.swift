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

/// One usable thing in a drop, before anything slow happens.
public enum DropItem: Sendable, Equatable {
    /// Bytes in hand: an image file, image data, or an inline `data:` image.
    case image(DroppedImage)
    /// A browser's file promise (Chrome); `index` is its place among the drag's
    /// `NSFilePromiseReceiver`s. `sourceURL` is the address the browser also offered.
    case promise(index: Int, sourceURL: String?)
    /// Only an address: DropLoader downloads it.
    case remote(URL)
}
