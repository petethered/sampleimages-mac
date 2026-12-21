import Foundation
@testable import CaptureCore

/// One canned HTTP answer, or a transport error.
public enum StubReply: Sendable {
    case http(status: Int, body: String, headers: [String: String] = [:])
    case failure(URLError.Code)
}

/// A recorded request, with the body read from the stream URLSession hands to protocols.
public struct RecordedRequest: Sendable {
    public let method: String
    public let path: String
    public let headers: [String: String]
    public let body: Data

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    public var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }
}

/// Routes each test's session to its own stub through an `X-Stub-ID` header,
/// so tests can run in parallel.
public final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let stubs = Locked<[String: Stub]>([:])

    public final class Stub: Sendable {
        public let replies: Locked<[StubReply]>
        public let requests = Locked<[RecordedRequest]>([])
        public init(_ replies: [StubReply]) { self.replies = Locked(replies) }
        public var last: RecordedRequest? { requests.get().last }
    }

    /// A session whose requests get `replies` in order (the last one repeats).
    public static func session(_ replies: StubReply...) -> (URLSession, Stub) {
        let id = UUID().uuidString
        let stub = Stub(replies)
        stubs.mutate { $0[id] = stub }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Stub-ID": id]
        return (URLSession(configuration: config), stub)
    }

    public override class func canInit(with request: URLRequest) -> Bool { true }
    public override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    public override func stopLoading() {}

    public override func startLoading() {
        let headers = request.allHTTPHeaderFields ?? [:]
        guard let id = headers["X-Stub-ID"], let stub = Self.stubs.get()[id] else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        stub.requests.mutate {
            $0.append(RecordedRequest(method: request.httpMethod ?? "GET", path: request.url?.path ?? "",
                                      headers: headers, body: Self.readBody(request)))
        }
        let reply = stub.replies.mutate { replies -> StubReply in
            replies.count > 1 ? replies.removeFirst() : replies[0]
        }
        switch reply {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .http(let status, let body, let extra):
            var fields = ["Content-Type": "application/json"]
            fields.merge(extra) { $1 }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

/// JSON for a success envelope wrapping `data`.
public func envelope(_ data: String, code: Int = 200) -> String {
    #"{"meta":{"code":\#(code),"timestamp":1797273334},"data":\#(data)}"#
}

/// JSON for an error envelope.
public func errorEnvelope(_ type: String, _ message: String = "message", code: Int) -> String {
    #"{"meta":{"code":\#(code),"timestamp":1797273334,"errorType":"\#(type)","errorMessage":"\#(message)"},"data":null,"error":"\#(message)"}"#
}

public let captureJSON = #"""
{"publicId":"7fKq2ZxN9mWb4RtY","kind":"screenshot","createdAt":1797273334,"uploadedAt":1797273335,
 "width":800,"height":600,"sizeBytes":1234,"mime":"image/png","shared":false,
 "url":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png?t=abc",
 "shareUrl":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png",
 "privateUrl":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png?t=abc",
 "thumbUrl":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.thumb.webp?t=abc",
 "originalUrl":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png?t=abc",
 "context":{"app":"Terminal","window":null,"url":null,"ocr":"","tags":[],"userTags":[],"notes":"","filename":null}}
"""#
