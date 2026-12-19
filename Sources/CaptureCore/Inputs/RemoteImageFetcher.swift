import Darwin
import Foundation

/// Downloads an image by its address. Tests use a fake.
public protocol RemoteImageFetching: Sendable {
    func fetch(_ url: URL) async throws -> Data
}

/// Downloads an image dragged from a browser when the browser offered only its address.
/// The same rules as the API's RemoteImage, so a page can't use a drop to reach the local
/// network:
///
/// - http/https on the default port, no credentials, at most 4000 characters;
/// - every IP the host resolves to must be public;
/// - at most 3 redirects, each checked the same way;
/// - 10 s, 25 MB while streaming, 2xx only, image bytes only;
/// - an ephemeral session with no cookies.
///
/// URLSession can't be pinned to the checked IP, so unlike the API a DNS answer could change
/// between check and fetch. That's acceptable here: this is the user's own Mac, already on
/// their own network.
public struct RemoteImageFetcher: RemoteImageFetching {
    public enum Failure: Error, Equatable {
        case refused, unreachable, status, tooLarge, notImage
    }

    static let maxURLLength = 4000
    static let maxRedirects = 3
    let resolver: @Sendable (String) -> [String]
    let maxBytes: Int

    public init(resolver: @escaping @Sendable (String) -> [String] = RemoteImageFetcher.resolve,
                maxBytes: Int = ImageNormalizer.maxUploadBytes) {
        self.resolver = resolver
        self.maxBytes = maxBytes
    }

    public func fetch(_ url: URL) async throws -> Data {
        try check(url)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        let guardian = RedirectGuard(fetcher: self)
        let session = URLSession(configuration: config, delegate: guardian, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("SampleImages/1.0 (+https://sampleimages.com)", forHTTPHeaderField: "User-Agent")
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw guardian.refused ? Failure.refused : Failure.unreachable
        }
        if guardian.refused { throw Failure.refused }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw Failure.status }
        if http.expectedContentLength > Int64(maxBytes) { throw Failure.tooLarge }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { throw Failure.tooLarge }
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.unreachable
        }
        guard Self.looksLikeImage(data) else { throw Failure.notImage }
        return data
    }

    /// Throws `.refused` for a bad scheme, port, credentials or a non-public address, and
    /// `.unreachable` when the host doesn't resolve.
    func check(_ url: URL) throws {
        guard url.absoluteString.count <= Self.maxURLLength,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == (scheme == "https" ? 443 : 80),
              let host = url.host(percentEncoded: false), !host.isEmpty
        else { throw Failure.refused }
        let literal = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let ips = Self.isIP(literal) ? [literal] : resolver(host)
        guard !ips.isEmpty else { throw Failure.unreachable }
        guard ips.allSatisfy(Self.isPublicIP) else { throw Failure.refused }
    }

    // MARK: - Addresses

    /// Only globally routable unicast addresses: the same list as the API's
    /// `RemoteImage::isPublicIp` (keep the two in step; both test files share their vectors).
    public static func isPublicIP(_ address: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            return isPublicV4(UInt32(bigEndian: v4.s_addr))
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, address, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: v6) { Array($0) }
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF {
            return isPublicV4(UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15]))
        }
        let first32 = UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
        if b[0..<8].allSatisfy({ $0 == 0 }) { return false }               // ::/64: ::, ::1, SIIT, compatible
        if b[0] & 0xFE == 0xFC { return false }                            // fc00::/7 unique-local
        if b[0] == 0xFE && b[1] & 0x80 == 0x80 { return false }            // fe80::/10, fec0::/10
        if b[0] == 0xFF { return false }                                   // multicast
        if first32 >> 16 == 0x2002 { return false }                        // 6to4
        if first32 == 0x2001_0000 { return false }                         // Teredo
        if first32 == 0x2001_0DB8 { return false }                         // documentation
        if first32 & 0xFFFF_FFF0 == 0x2001_0010 { return false }           // ORCHID
        if first32 == 0x0064_FF9B { return false }                         // NAT64 /96 and /48
        if first32 == 0x0100_0000 && b[4..<8].allSatisfy({ $0 == 0 }) { return false } // discard 100::/64
        return true
    }

    private static func isPublicV4(_ n: UInt32) -> Bool {
        let blocked: [(UInt32, UInt32)] = [
            (0x0000_0000, 8), (0x0A00_0000, 8), (0x6440_0000, 10), (0x7F00_0000, 8), (0xA9FE_0000, 16),
            (0xAC10_0000, 12), (0xC000_0000, 24), (0xC000_0200, 24), (0xC058_6300, 24), (0xC0A8_0000, 16), (0xC612_0000, 15),
            (0xC633_6400, 24), (0xCB00_7100, 24), (0xE000_0000, 4), (0xF000_0000, 4),
        ]
        return !blocked.contains { base, bits in n >> (32 - bits) == base >> (32 - bits) }
    }

    private static func isIP(_ s: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return inet_pton(AF_INET, s, &v4) == 1 || inet_pton(AF_INET6, s, &v6) == 1
    }

    /// The host's IPv4 and IPv6 addresses (getaddrinfo).
    @Sendable public static func resolve(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(list) }
        var out: [String] = []
        for info in sequence(first: first, next: { $0.pointee.ai_next }) {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                out.append(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
        }
        return out
    }

    /// PNG, JPEG, GIF, WebP, TIFF, BMP, or an ISO-BMFF image (HEIC, AVIF), by magic bytes.
    public static func looksLikeImage(_ data: Data) -> Bool {
        let b = [UInt8](data.prefix(12))
        func starts(_ p: [UInt8]) -> Bool { b.count >= p.count && Array(b[0..<p.count]) == p }
        if starts([0x89, 0x50, 0x4E, 0x47]) || starts([0xFF, 0xD8, 0xFF]) || starts(Array("GIF8".utf8))
            || starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) || starts(Array("BM".utf8)) { return true }
        if b.count >= 12, starts(Array("RIFF".utf8)), Array(b[8..<12]) == Array("WEBP".utf8) { return true }
        if b.count >= 12, Array(b[4..<8]) == Array("ftyp".utf8),
           ["heic", "heix", "mif1", "msf1", "heif", "hevc", "avif", "avis"].contains(String(decoding: b[8..<12], as: UTF8.self)) { return true }
        return false
    }
}

/// Checks every redirect with the fetcher's rules and stops after three.
/// Safe to share because its mutable state is guarded by `lock`.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let fetcher: RemoteImageFetcher
    private let lock = NSLock()
    private var redirects = 0
    private var _refused = false
    var refused: Bool { lock.withLock { _refused } }

    init(fetcher: RemoteImageFetcher) { self.fetcher = fetcher }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        let count = lock.withLock { redirects += 1; return redirects }
        guard count <= RemoteImageFetcher.maxRedirects, let url = request.url, (try? fetcher.check(url)) != nil else {
            lock.withLock { _refused = true }
            task.cancel()
            return nil
        }
        return request
    }
}
