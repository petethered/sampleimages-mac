import Foundation

/// The API calls the app makes. `APIClient` talks to api.sampleimages.com; tests use fakes.
public protocol CaptureAPI: Sendable {
    func signIn(email: String, password: String, deviceName: String) async throws -> (token: String, emailVerified: Bool)
    func upload(file: Data, mime: String, filename: String, meta: CaptureMeta) async throws -> UploadResult
    func capture(_ publicId: String) async throws -> RemoteCapture
    func setShared(_ publicId: String, _ shared: Bool) async throws -> RemoteCapture
    /// Deletes the capture's files and every link to it.
    func deleteCapture(_ publicId: String) async throws
    func me() async throws -> (email: String, emailVerified: Bool)
    /// A subscribe-only Ably token for the account's channel.
    func realtimeToken() async throws -> RealtimeToken
    /// The account's newest captures, from any device.
    func recentCaptures(limit: Int) async throws -> [RemoteCapture]
    /// The bytes behind a signed image link (no Authorization: the link carries its own token).
    func download(_ url: URL) async throws -> Data
}

/// The success envelope: `{meta, data, pagination?}`. Only `data` matters here.
private struct Envelope<T: Decodable>: Decodable {
    let data: T
}

public final class APIClient: CaptureAPI {
    private let base: URL
    private let session: URLSession
    private let token: @Sendable () -> String?

    /// The API's limit for a device name (it counts bytes; a longer one is replaced with "Mac").
    static let deviceNameBytes = 100
    static let uploadTimeout: TimeInterval = 60
    static let requestTimeout: TimeInterval = 15

    /// The API stores at most 25 MB a capture; a little room for re-encoding.
    public static let defaultMaxDownloadBytes = 30_000_000
    private let maxDownloadBytes: Int

    public init(base: URL, session: URLSession = .shared, token: @escaping @Sendable () -> String?,
                maxDownloadBytes: Int = defaultMaxDownloadBytes) {
        self.base = base
        self.session = session
        self.token = token
        self.maxDownloadBytes = maxDownloadBytes
    }

    public func signIn(email: String, password: String, deviceName: String) async throws -> (token: String, emailVerified: Bool) {
        struct Body: Encodable { let email, password, name: String }
        struct Me: Decodable { let emailVerified: Bool }
        struct Signed: Decodable { let token: String; let user: Me }
        let name = Self.prefix(deviceName, maxUTF8Bytes: Self.deviceNameBytes)
        let signed: Signed = try await send(json("POST", "/api/device", Body(email: email, password: password, name: name), auth: false))
        return (signed.token, signed.user.emailVerified)
    }

    public func upload(file: Data, mime: String, filename: String, meta: CaptureMeta) async throws -> UploadResult {
        var form = Multipart()
        form.addField("meta", String(decoding: try JSONEncoder().encode(meta.truncated()), as: UTF8.self))
        form.addFile("file", filename: filename, mime: mime, data: file)
        var request = request("POST", "/api/capture", auth: true, timeout: Self.uploadTimeout)
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.body
        struct Existing: Decodable { let existing: Bool? }
        let (data, http) = try await perform(request)
        let capture: RemoteCapture = try decodeData(data, status: http.statusCode)
        let existing: Existing = try decodeData(data, status: http.statusCode)
        return UploadResult(capture: capture, existing: existing.existing ?? false)
    }

    public func capture(_ publicId: String) async throws -> RemoteCapture {
        try await send(request("GET", "/api/capture/\(Self.pathSafe(publicId))", auth: true))
    }

    public func setShared(_ publicId: String, _ shared: Bool) async throws -> RemoteCapture {
        struct Body: Encodable { let shared: Bool }
        return try await send(json("PATCH", "/api/capture/\(Self.pathSafe(publicId))", Body(shared: shared), auth: true))
    }

    public func deleteCapture(_ publicId: String) async throws {
        _ = try await perform(request("DELETE", "/api/capture/\(Self.pathSafe(publicId))", auth: true))
    }

    public func me() async throws -> (email: String, emailVerified: Bool) {
        struct Me: Decodable { let email: String; let emailVerified: Bool }
        let me: Me = try await send(request("GET", "/api/me", auth: true))
        return (me.email, me.emailVerified)
    }

    public func realtimeToken() async throws -> RealtimeToken {
        var r = request("GET", "/api/realtime/token", auth: true)
        r.url = r.url.map { url in
            var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "client", value: "mac")]
            return c.url!
        }
        return try await send(r)
    }

    public func recentCaptures(limit: Int) async throws -> [RemoteCapture] {
        var r = request("GET", "/api/captures", auth: true)
        r.url = r.url.map { url in
            var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "limit", value: String(limit))]
            return c.url!
        }
        return try await send(r)
    }

    /// Image links come from the API's own answers, but they are still checked: https only, on the
    /// API's domain (api.example.com → example.com and its subdomains), and no bigger than the cap.
    public func download(_ url: URL) async throws -> Data {
        guard Self.isOwnImageLink(url, base: base) else {
            throw APIError.rejected(status: 0, message: "That image link isn't on SampleImages.")
        }
        var r = URLRequest(url: url, timeoutInterval: Self.uploadTimeout)
        r.httpMethod = "GET"
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: r)
        } catch let error as URLError {
            throw APIError.network(Self.describe(error.code))
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.network("no HTTP response") }
        let tooBig = APIError.rejected(status: http.statusCode, message: "The image is bigger than SampleImages allows.")
        if http.expectedContentLength > maxDownloadBytes { throw tooBig }
        var data = Data()
        if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxDownloadBytes { throw tooBig }
            }
        } catch let error as URLError {
            throw APIError.network(Self.describe(error.code))
        }
        guard (200..<300).contains(http.statusCode) else { throw Self.error(status: http.statusCode, data: data, response: http) }
        return data
    }

    static func isOwnImageLink(_ url: URL, base: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(),
              let apiHost = base.host()?.lowercased() else { return false }
        let labels = apiHost.split(separator: ".")
        let domain = labels.count > 2 ? labels.dropFirst().joined(separator: ".") : apiHost
        return host == apiHost || host == domain || host.hasSuffix("." + domain)
    }

    // MARK: - Plumbing

    private func request(_ method: String, _ path: String, auth: Bool, timeout: TimeInterval = requestTimeout) -> URLRequest {
        var request = URLRequest(url: base.appending(path: path), timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if auth, let token = token() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func json(_ method: String, _ path: String, _ body: some Encodable, auth: Bool) throws -> URLRequest {
        var request = request(method, path, auth: auth)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, http) = try await perform(request)
        return try decodeData(data, status: http.statusCode)
    }

    /// Runs the request and turns every non-2xx answer or transport failure into an `APIError`.
    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw APIError.network(Self.describe(error.code))
        } catch {
            throw APIError.network("transport")
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.network("no HTTP response") }
        guard (200..<300).contains(http.statusCode) else { throw Self.error(status: http.statusCode, data: data, response: http) }
        return (data, http)
    }

    private func decodeData<T: Decodable>(_ data: Data, status: Int) throws -> T {
        do {
            return try JSONDecoder().decode(Envelope<T>.self, from: data).data
        } catch {
            // A 2xx we can't read won't read any better next time: don't retry it.
            throw APIError.rejected(status: status, message: "The server's answer couldn't be read.")
        }
    }

    /// Maps by `errorType` first (a 401 from sign-in is `invalidLogin`, a 413 can be `invalidField`), then by status.
    static func error(status: Int, data: Data, response: HTTPURLResponse) -> APIError {
        struct Meta: Decodable { let errorType: String?; let errorMessage: String? }
        struct Body: Decodable { let meta: Meta }
        let meta = (try? JSONDecoder().decode(Body.self, from: data))?.meta
        let message = meta?.errorMessage ?? HTTPURLResponse.localizedString(forStatusCode: status)
        switch meta?.errorType {
        case "invalidLogin": return .invalidLogin
        case "unauthorized": return .unauthorized
        case "emailNotVerified": return .emailNotVerified
        case "tooLarge": return .tooLarge
        case "unsupportedType": return .unsupportedType
        case "invalidField": return .invalidField(message)
        case "rateLimited": return .rateLimited(retryAfter: retryAfter(response))
        default: break
        }
        switch status {
        case 401: return .unauthorized
        case 413: return .tooLarge
        case 415: return .unsupportedType
        case 429: return .rateLimited(retryAfter: retryAfter(response))
        case 400..<500: return .rejected(status: status, message: message)
        default: return .server(status)
        }
    }

    private static func retryAfter(_ response: HTTPURLResponse) -> Int? {
        response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// The longest prefix of whole characters that fits in `maxUTF8Bytes`.
    static func prefix(_ s: String, maxUTF8Bytes: Int) -> String {
        var out = "", used = 0
        for ch in s {
            let n = ch.utf8.count
            guard used + n <= maxUTF8Bytes else { break }
            out.append(ch); used += n
        }
        return out
    }

    private static func pathSafe(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
    }

    private static func describe(_ code: URLError.Code) -> String {
        switch code {
        case .notConnectedToInternet: "notConnectedToInternet"
        case .timedOut: "timedOut"
        case .cannotFindHost, .dnsLookupFailed: "cannotFindHost"
        case .cannotConnectToHost: "cannotConnectToHost"
        case .networkConnectionLost: "networkConnectionLost"
        case .secureConnectionFailed: "secureConnectionFailed"
        default: "urlError \(code.rawValue)"
        }
    }
}
