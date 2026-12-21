import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

struct LogTextTests {
    @Test func nsErrorKeepsDomainAndCodeOnly() {
        let error = NSError(domain: NSCocoaErrorDomain, code: 4,
                            userInfo: [NSFilePathErrorKey: "/Users/tester/Library/secret-report.png",
                                       NSLocalizedDescriptionKey: "“secret-report.png” couldn’t be removed."])
        let text = LogText.describe(error)
        #expect(text == "NSCocoaErrorDomain 4")
        #expect(!text.contains("secret"))
    }

    @Test func swiftErrorKeepsTypeAndCaseNameOnly() {
        let text = LogText.describe(APIError.invalidField("my private note"))
        #expect(!text.contains("private"))
        #expect(text.hasPrefix("APIError"))
    }
}
