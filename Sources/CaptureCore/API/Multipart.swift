import Foundation

/// Builds a multipart/form-data body.
public struct Multipart {
    public let boundary: String
    private var parts = Data()

    public init(boundary: String = "capture-\(UUID().uuidString)") {
        self.boundary = boundary
    }

    public mutating func addField(_ name: String, _ value: String) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(name))\"\r\n\r\n")
        append(value)
        append("\r\n")
    }

    public mutating func addFile(_ name: String, filename: String, mime: String, data: Data) {
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(name))\"; filename=\"\(Self.quoted(filename))\"\r\n")
        append("Content-Type: \(mime)\r\n\r\n")
        parts.append(data)
        append("\r\n")
    }

    public var body: Data { parts + Data("--\(boundary)--\r\n".utf8) }
    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    private mutating func append(_ s: String) { parts.append(Data(s.utf8)) }

    /// Percent-encodes the characters that would break out of a quoted header value.
    private static func quoted(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }
}
