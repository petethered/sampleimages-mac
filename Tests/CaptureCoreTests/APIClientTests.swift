import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

struct APIClientTests {
    private let base = URL(string: "https://api.example.test")!

    private func client(_ session: URLSession, token: String? = "t") -> APIClient {
        APIClient(base: base, session: session, token: { token })
    }

    private func meta() -> CaptureMeta {
        CaptureMeta(kind: .screenshot, createdAt: 1_797_273_334, app: "Terminal", window: "ssh user@host",
                    url: nil, ocr: "Error 502", tags: ["terminal"], filename: nil)
    }

    @Test func signInSendsJSON() async throws {
        let (session, stub) = StubURLProtocol.session(
            .http(status: 201, body: envelope(#"{"token":"dev-token","user":{"email":"a@b.c","emailVerified":true,"shareByDefault":false}}"#, code: 201)))
        let result = try await client(session, token: nil).signIn(email: "a@b.c", password: "pw", deviceName: "Mac")
        #expect(result.token == "dev-token")
        #expect(result.emailVerified)
        let req = try #require(stub.last)
        #expect(req.method == "POST")
        #expect(req.path == "/api/device")
        #expect(req.header("Content-Type") == "application/json")
        #expect(req.header("Authorization") == nil)
        #expect(Set(req.json.keys) == ["email", "password", "name"])
        #expect(req.json["name"] as? String == "Mac")
    }

    @Test func signInMaps401ToInvalidLogin() async {
        let (session, _) = StubURLProtocol.session(.http(status: 401, body: errorEnvelope("invalidLogin", code: 401)))
        await #expect(throws: APIError.invalidLogin) {
            _ = try await client(session, token: nil).signIn(email: "a@b.c", password: "x", deviceName: "Mac")
        }
    }

    @Test func signInMaps429ToRateLimited() async {
        let (session, _) = StubURLProtocol.session(.http(status: 429, body: errorEnvelope("rateLimited", code: 429)))
        await #expect(throws: APIError.rateLimited(retryAfter: nil)) {
            _ = try await client(session, token: nil).signIn(email: "a@b.c", password: "x", deviceName: "Mac")
        }
    }

    @Test func uploadSendsBearerAndMultipart() async throws {
        let (session, stub) = StubURLProtocol.session(.http(status: 201, body: envelope(captureJSON, code: 201)))
        _ = try await client(session).upload(file: Data([0x89, 0x50, 0x4E, 0x47]), mime: "image/png", filename: "x.png", meta: meta())
        let req = try #require(stub.last)
        #expect(req.method == "POST")
        #expect(req.path == "/api/capture")
        #expect(req.header("Authorization") == "Bearer t")
        #expect(req.header("Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        let body = String(decoding: req.body, as: UTF8.self)
        #expect(body.contains(#"Content-Disposition: form-data; name="file"; filename="x.png""#))
        #expect(body.contains("Content-Type: image/png"))
        #expect(body.contains(#"Content-Disposition: form-data; name="meta""#))
        let metaJSON = try #require(body.components(separatedBy: "name=\"meta\"\r\n\r\n").last?.components(separatedBy: "\r\n--").first)
        let decoded = try JSONDecoder().decode(CaptureMeta.self, from: Data(metaJSON.utf8))
        #expect(decoded == meta())
    }

    @Test func upload201() async throws {
        let (session, _) = StubURLProtocol.session(.http(status: 201, body: envelope(captureJSON, code: 201)))
        let result = try await client(session).upload(file: Data([1]), mime: "image/png", filename: "x.png", meta: meta())
        #expect(result.existing == false)
        #expect(result.capture.publicId == "7fKq2ZxN9mWb4RtY")
        #expect(result.capture.url.hasSuffix("?t=abc"))
        #expect(result.capture.shareUrl == "https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png")
        #expect(result.capture.shared == false)
    }

    @Test func upload200Existing() async throws {
        let existing = captureJSON.replacingOccurrences(of: #""shared":false"#, with: #""shared":false,"existing":true"#)
        let (session, _) = StubURLProtocol.session(.http(status: 200, body: envelope(existing)))
        let result = try await client(session).upload(file: Data([1]), mime: "image/png", filename: "x.png", meta: meta())
        #expect(result.existing == true)
    }

    @Test(arguments: [
        (StubReply.http(status: 401, body: errorEnvelope("unauthorized", code: 401)), APIError.unauthorized),
        (.http(status: 403, body: errorEnvelope("emailNotVerified", code: 403)), .emailNotVerified),
        (.http(status: 413, body: errorEnvelope("tooLarge", code: 413)), .tooLarge),
        (.http(status: 415, body: errorEnvelope("unsupportedType", code: 415)), .unsupportedType),
        (.http(status: 400, body: errorEnvelope("invalidField", "shared must be true or false.", code: 400)), .invalidField("shared must be true or false.")),
        (.http(status: 413, body: errorEnvelope("invalidField", "meta is too large.", code: 413)), .invalidField("meta is too large.")),
        (.http(status: 429, body: errorEnvelope("rateLimited", code: 429), headers: ["Retry-After": "30"]), .rateLimited(retryAfter: 30)),
        (.http(status: 502, body: "<html>Bad Gateway</html>", headers: ["Content-Type": "text/html"]), .server(502)),
        (.http(status: 500, body: errorEnvelope("serverError", code: 500)), .server(500)),
        (.http(status: 404, body: errorEnvelope("notFound", "No such capture.", code: 404)), .rejected(status: 404, message: "No such capture.")),
        (.failure(.notConnectedToInternet), .network("notConnectedToInternet")),
    ])
    func uploadErrorMapping(reply: StubReply, expected: APIError) async {
        let (session, _) = StubURLProtocol.session(reply)
        await #expect(throws: expected) {
            _ = try await client(session).upload(file: Data([1]), mime: "image/png", filename: "x.png", meta: meta())
        }
    }

    @Test func permanence() {
        #expect(APIError.tooLarge.isPermanent)
        #expect(APIError.unsupportedType.isPermanent)
        #expect(APIError.invalidField("x").isPermanent)
        #expect(APIError.rejected(status: 404, message: "x").isPermanent)
        #expect(!APIError.server(502).isPermanent)
        #expect(!APIError.network("x").isPermanent)
        #expect(!APIError.emailNotVerified.isPermanent)
    }

    @Test func setSharedSendsPatchJSON() async throws {
        let shared = captureJSON.replacingOccurrences(of: #""shared":false"#, with: #""shared":true"#)
        let (session, stub) = StubURLProtocol.session(.http(status: 200, body: envelope(shared)))
        let capture = try await client(session).setShared("abc", true)
        #expect(capture.shared)
        let req = try #require(stub.last)
        #expect(req.method == "PATCH")
        #expect(req.path == "/api/capture/abc")
        #expect(req.header("Content-Type") == "application/json")
        #expect(req.header("Authorization") == "Bearer t")
        #expect(String(decoding: req.body, as: UTF8.self) == #"{"shared":true}"#)
    }

    @Test func deleteCaptureSendsDelete() async throws {
        let (session, stub) = StubURLProtocol.session(.http(status: 200, body: #"{"meta":{},"data":{"ok":true}}"#))
        try await client(session).deleteCapture("abc")
        let req = try #require(stub.last)
        #expect(req.method == "DELETE")
        #expect(req.path == "/api/capture/abc")
        #expect(req.header("Authorization") == "Bearer t")
    }

    @Test func captureFetchesOne() async throws {
        let (session, stub) = StubURLProtocol.session(.http(status: 200, body: envelope(captureJSON)))
        let capture = try await client(session).capture("7fKq2ZxN9mWb4RtY")
        #expect(capture.privateUrl.hasSuffix("?t=abc"))
        #expect(stub.last?.method == "GET")
        #expect(stub.last?.path == "/api/capture/7fKq2ZxN9mWb4RtY")
    }

    @Test func meReadsVerification() async throws {
        let (session, _) = StubURLProtocol.session(.http(status: 200, body: envelope(#"{"email":"a@b.c","emailVerified":false,"shareByDefault":false}"#)))
        let me = try await client(session).me()
        #expect(me.email == "a@b.c")
        #expect(me.emailVerified == false)
    }

    @Test func metaTruncation() {
        let long = CaptureMeta(kind: .clipboard, createdAt: 1, app: String(repeating: "a", count: 300),
                               window: String(repeating: "w", count: 2000), url: String(repeating: "u", count: 5000),
                               ocr: String(repeating: "o", count: 120_000),
                               tags: (0..<60).map { "tag\($0)" } + [], filename: String(repeating: "f", count: 600))
        let withLongTag = CaptureMeta(kind: .clipboard, createdAt: 1, app: nil, window: nil, url: nil, ocr: "",
                                      tags: [String(repeating: "t", count: 150)], filename: nil)
        let t = long.truncated()
        #expect(t.app?.count == 200)
        #expect(t.window?.count == 1000)
        #expect(t.url?.count == 4000)
        #expect(t.ocr.count == 100_000)
        #expect(t.tags.count == 50)
        #expect(t.filename?.count == 500)
        #expect(withLongTag.truncated().tags == [String(repeating: "t", count: 100)])
    }


    // MARK: download (signed image links from the API's answers)

    @Test func downloadFetchesAnImageLinkOnTheAPIsDomain() async throws {
        let (session, stub) = StubURLProtocol.session(.http(status: 200, body: "png"))
        let url = URL(string: "https://example.test/i/abc123.png?t=x")!
        #expect(try await client(session).download(url) == Data("png".utf8))
        #expect(stub.last?.header("Authorization") == nil)
    }

    @Test func downloadRefusesPlainHTTP() async {
        let (session, stub) = StubURLProtocol.session(.http(status: 200, body: "png"))
        await #expect(throws: APIError.self) { _ = try await client(session).download(URL(string: "http://example.test/i/abc.png")!) }
        #expect(stub.last == nil)
    }

    @Test func downloadRefusesOtherHosts() async {
        let (session, stub) = StubURLProtocol.session(.http(status: 200, body: "png"))
        for address in ["https://elsewhere.test/i/abc.png", "https://example.test.evil.test/i/abc.png", "https://notexample.test/i/a.png"] {
            await #expect(throws: APIError.self, "\(address)") { _ = try await client(session).download(URL(string: address)!) }
        }
        #expect(stub.last == nil)
    }

    @Test func downloadStopsOverTheSizeCap() async {
        let (session, _) = StubURLProtocol.session(.http(status: 200, body: String(repeating: "x", count: 2_000)))
        let small = APIClient(base: base, session: session, token: { "t" }, maxDownloadBytes: 1_000)
        await #expect(throws: APIError.self) { _ = try await small.download(URL(string: "https://example.test/i/big.png")!) }
    }
}

struct APIClientReviewTests {
    @Test func unreadable2xxIsPermanent() async {
        let (session, _) = StubURLProtocol.session(.http(status: 201, body: #"{"meta":{"code":201},"data":{"oops":1}}"#))
        let client = APIClient(base: URL(string: "https://api.example.test")!, session: session, token: { "t" })
        await #expect(throws: APIError.rejected(status: 201, message: "The server's answer couldn't be read.")) {
            _ = try await client.upload(file: Data([1]), mime: "image/png", filename: "x.png",
                                        meta: CaptureMeta(kind: .clipboard, createdAt: 1, app: nil, window: nil, url: nil, ocr: "", tags: [], filename: nil))
        }
    }
}

struct DeviceNameTests {
    @Test func longDeviceNameCutTo100Bytes() async throws {
        let (session, stub) = StubURLProtocol.session(
            .http(status: 201, body: envelope(#"{"token":"t","user":{"email":"a@b.c","emailVerified":true,"shareByDefault":false}}"#, code: 201)))
        let client = APIClient(base: URL(string: "https://api.example.test")!, session: session, token: { nil })
        _ = try await client.signIn(email: "a@b.c", password: "p", deviceName: String(repeating: "é", count: 80))
        let name = try #require(stub.last?.json["name"] as? String)
        #expect(name.utf8.count <= 100)
        #expect(name == String(repeating: "é", count: 50))
    }
}
