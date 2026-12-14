import Foundation

/// When a stored link is fresh enough to hand out. Private links die at the UTC midnight
/// after 30 days, so an old one has to be refreshed before it's copied.
public enum LinkPolicy {
    public static let refreshAfter: TimeInterval = 24 * 3600
    public static let minimumLife: TimeInterval = 7 * 86_400

    public static func needsRefresh(fetchedAt: Date?, now: Date) -> Bool {
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) > refreshAfter
    }

    /// The expiry a private link's `t` token claims: base64url of an 8-byte big-endian unix
    /// time followed by a 16-byte MAC (api/src/LinkToken.php). Nil if it isn't shaped like that.
    public static func expiry(ofPrivateURL url: String) -> Date? {
        guard let token = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "t" })?.value else { return nil }
        var b64 = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        guard let raw = Data(base64Encoded: b64), raw.count == 24 else { return nil }
        let seconds = raw.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    /// Shared links never expire. A private link needs at least 7 days left.
    public static func safeToCopy(_ url: String, shared: Bool, now: Date) -> Bool {
        if shared { return true }
        guard let expiry = expiry(ofPrivateURL: url) else { return false }
        return expiry.timeIntervalSince(now) >= minimumLife
    }
}
