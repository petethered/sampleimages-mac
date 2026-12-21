import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

struct MultipartTests {
    @Test func multipartLayout() {
        var m = Multipart(boundary: "BOUND")
        m.addField("meta", #"{"a":1}"#)
        m.addFile("file", filename: "x.png", mime: "image/png", data: Data("PNG".utf8))
        let expected = "--BOUND\r\n"
            + "Content-Disposition: form-data; name=\"meta\"\r\n\r\n"
            + "{\"a\":1}\r\n"
            + "--BOUND\r\n"
            + "Content-Disposition: form-data; name=\"file\"; filename=\"x.png\"\r\n"
            + "Content-Type: image/png\r\n\r\n"
            + "PNG\r\n"
            + "--BOUND--\r\n"
        #expect(String(decoding: m.body, as: UTF8.self) == expected)
        #expect(m.contentType == "multipart/form-data; boundary=BOUND")
    }

    @Test func quotesInFilenameAreEscaped() {
        var m = Multipart(boundary: "B")
        m.addFile("file", filename: "a\"b\r\n.png", mime: "image/png", data: Data())
        #expect(String(decoding: m.body, as: UTF8.self).contains(#"filename="a%22b%0D%0A.png""#))
    }
}
