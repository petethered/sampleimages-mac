import AppKit
import Foundation
import UniformTypeIdentifiers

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

/// Turns a drag's pasteboard into drop items, in order. For each pasteboard item, the
/// first of these that applies:
///
/// 1. a file URL of an image: its bytes and name (the file is only read, never changed);
/// 2. image data (PNG, TIFF, JPEG, HEIC), with the item's http(s) address as its source;
/// 3. a file promise;
/// 4. an address: an inline `data:image/…;base64` image is decoded, http(s) is `.remote`.
///
/// Anything else (other files, folders, text, other schemes) is counted as skipped.
public enum DropReader {
    static let imageTypes: [NSPasteboard.PasteboardType] = PasteboardFilter.imageTypes.map { .init($0.identifier) }
    static let promiseTypes: [NSPasteboard.PasteboardType] = NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }
    /// Every type a drop target should register for.
    public static let draggedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL] + imageTypes + promiseTypes

    /// A quick look at the types only, for hovering: reading the data would make a browser
    /// render its image on every mouse move.
    @MainActor
    public static func mightAccept(_ pasteboard: NSPasteboard) -> Bool {
        (pasteboard.pasteboardItems ?? []).contains { item in item.types.contains { draggedTypes.contains($0) } }
    }

    @MainActor
    public static func items(from pasteboard: NSPasteboard) -> (items: [DropItem], skipped: Int) {
        var items: [DropItem] = []
        var skipped = 0
        var promises = 0
        for item in pasteboard.pasteboardItems ?? [] {
            let address = item.string(forType: .URL)
            // readObjects(forClasses: [NSFilePromiseReceiver]) gives one receiver per item that
            // carries a promise, whichever rule below is used, so count them all.
            let hasPromise = item.types.contains(where: promiseTypes.contains)
            defer { if hasPromise { promises += 1 } }
            if let fileURL = item.string(forType: .fileURL).flatMap(URL.init(string:)), fileURL.isFileURL {
                if let image = readImageFile(fileURL) { items.append(.image(image)) } else { skipped += 1 }
            } else if let type = imageTypes.first(where: { item.types.contains($0) }), let data = item.data(forType: type) {
                items.append(.image(DroppedImage(data: data, filename: nil, sourceURL: webAddress(address))))
            } else if hasPromise {
                items.append(.promise(index: promises, sourceURL: webAddress(address)))
                promises += 1
            } else if let address, let found = fromAddress(address) {
                items.append(found)
            } else {
                skipped += 1
            }
        }
        return (items, skipped)
    }

    static func readImageFile(_ url: URL) -> DroppedImage? {
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey])
        guard values?.isDirectory != true, values?.contentType?.conforms(to: .image) == true,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return DroppedImage(data: data, filename: url.lastPathComponent, sourceURL: nil)
    }

    static func webAddress(_ string: String?) -> String? {
        guard let string, let url = URL(string: string), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return string
    }

    static func fromAddress(_ string: String) -> DropItem? {
        let lower = string.lowercased()
        if lower.hasPrefix("data:image/"), let comma = string.firstIndex(of: ","),
           string[..<comma].lowercased().hasSuffix(";base64"),
           let data = Data(base64Encoded: String(string[string.index(after: comma)...]), options: .ignoreUnknownCharacters) {
            return .image(DroppedImage(data: data, filename: nil, sourceURL: nil))
        }
        if webAddress(string) != nil, let url = URL(string: string) { return .remote(url) }
        return nil
    }
}
