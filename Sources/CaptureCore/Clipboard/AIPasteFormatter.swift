import Foundation

/// The "Copy for AI paste" block: the link plus enough context for a remote Claude session
/// to know what it's looking at before it fetches the image.
public enum AIPasteFormatter {
    public static let ocrLimit = 500
    public static let tagLimit = 8

    public static func format(_ r: CaptureRecord, link: String, timeZone: TimeZone) -> String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = timeZone
        date.dateFormat = "yyyy-MM-dd HH:mm"

        var source: [String] = []
        switch (r.meta.app?.nilIfBlank, r.meta.window?.nilIfBlank) {
        case let (app?, window?): source.append("\(app) — \"\(window)\"")
        case let (app?, nil): source.append(app)
        case let (nil, window?): source.append("\"\(window)\"")
        case (nil, nil): break
        }
        source.append(date.string(from: r.createdAt))

        let word = r.kind == .screenshot ? "Screenshot" : "Image"
        var lines = ["\(word) (\(source.joined(separator: ", "))):", link]
        if let url = r.meta.url?.nilIfBlank { lines.append("Page: \(url)") }
        let ocr = r.meta.ocr.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !ocr.isEmpty {
            let trimmed = ocr.count > ocrLimit ? String(ocr.prefix(ocrLimit)) + "…" : ocr
            lines.append("Text in image: \"\(trimmed)\"")
        }
        if !r.meta.tags.isEmpty { lines.append("Tags: " + r.meta.tags.prefix(tagLimit).joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }
}

extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}
