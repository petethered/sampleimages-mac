import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

/// A private link whose token claims `expiry`, laid out like api/src/LinkToken.php.
func privateLink(expiry: Date, id: String = "7fKq2ZxN9mWb4RtY") -> String {
    var be = UInt64(expiry.timeIntervalSince1970).bigEndian
    let raw = Data(bytes: &be, count: 8) + Data(count: 16)
    let token = raw.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    return "https://capture.sampleimages.com/i/\(id).png?t=\(token)"
}

struct LinkPolicyTests {
    let now = Date(timeIntervalSince1970: 1_797_000_000)

    @Test func refreshAfter24h() {
        #expect(LinkPolicy.needsRefresh(fetchedAt: nil, now: now))
        #expect(!LinkPolicy.needsRefresh(fetchedAt: now.addingTimeInterval(-23 * 3600), now: now))
        #expect(LinkPolicy.needsRefresh(fetchedAt: now.addingTimeInterval(-25 * 3600), now: now))
    }

    @Test func expiryParsedFromToken() {
        let link = privateLink(expiry: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(LinkPolicy.expiry(ofPrivateURL: link) == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func garbageTokenNil() {
        #expect(LinkPolicy.expiry(ofPrivateURL: "https://capture.sampleimages.com/i/x.png?t=abc") == nil)
        #expect(LinkPolicy.expiry(ofPrivateURL: "https://capture.sampleimages.com/i/x.png") == nil)
        #expect(LinkPolicy.expiry(ofPrivateURL: "not a url") == nil)
    }

    @Test func sharedAlwaysSafe() {
        #expect(LinkPolicy.safeToCopy("https://capture.sampleimages.com/i/x.png", shared: true, now: now))
    }

    @Test func privateUnder7DaysUnsafe() {
        #expect(!LinkPolicy.safeToCopy(privateLink(expiry: now.addingTimeInterval(6 * 86_400)), shared: false, now: now))
        #expect(LinkPolicy.safeToCopy(privateLink(expiry: now.addingTimeInterval(8 * 86_400)), shared: false, now: now))
        #expect(!LinkPolicy.safeToCopy("https://capture.sampleimages.com/i/x.png?t=junk", shared: false, now: now))
    }
}
