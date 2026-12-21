import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

struct RemoteImageFetcherTests {
    @Test func onlyPublicAddressesCount() {
        for ip in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "192.168.1.1", "169.254.169.254", "100.64.0.1", "0.0.0.0",
                   "224.0.0.1", "::1", "::", "fc00::1", "fe80::1", "::ffff:127.0.0.1", "::ffff:10.0.0.1", "not-an-ip",
                   // the same vectors as api/tests/Unit/RemoteImageTest.php
                   "192.0.0.1", "192.0.2.1", "198.18.0.1", "198.51.100.1", "203.0.113.1", "192.88.99.1", "239.1.1.1",
                   "255.255.255.255", "ff02::1", "fec0::1", "2001:db8::1", "100::1", "2001:10::1",
                   "64:ff9b::a9fe:a9fe", "64:ff9b::7f00:1", "64:ff9b:1::1", "::ffff:0:7f00:1", "2002:7f00:1::", "2001::1"] {
            #expect(!RemoteImageFetcher.isPublicIP(ip), "\(ip)")
        }
        #expect(RemoteImageFetcher.isPublicIP("93.184.216.34"))
        #expect(RemoteImageFetcher.isPublicIP("2606:2800:220:1::"))
    }

    @Test func refusesSchemesPortsCredentialsAndLongURLs() async {
        let fetcher = RemoteImageFetcher(resolver: { _ in ["93.184.216.34"] })
        for address in ["ftp://x.example/a.png", "file:///etc/passwd", "https://u:p@x.example/a.png",
                        "https://x.example:8443/a.png", "https://x.example/" + String(repeating: "a", count: 4000)] {
            await #expect(throws: RemoteImageFetcher.Failure.refused, "\(address)") {
                try await fetcher.fetch(URL(string: address)!)
            }
        }
    }

    @Test func refusesHostsResolvingToPrivateAddresses() async {
        let fetcher = RemoteImageFetcher(resolver: { host in host == "sneaky.example" ? ["93.184.216.34", "10.0.0.5"] : [] })
        await #expect(throws: RemoteImageFetcher.Failure.refused) { try await fetcher.fetch(URL(string: "https://sneaky.example/a.png")!) }
        await #expect(throws: RemoteImageFetcher.Failure.refused) { try await fetcher.fetch(URL(string: "http://127.0.0.1/a.png")!) }
        await #expect(throws: RemoteImageFetcher.Failure.unreachable) { try await fetcher.fetch(URL(string: "https://nowhere.example/a.png")!) }
    }

    @Test func recognisesImageBytes() {
        #expect(RemoteImageFetcher.looksLikeImage(Fixtures.encode(Fixtures.blocks(seed: 1), as: .png)))
        #expect(RemoteImageFetcher.looksLikeImage(Data([0xFF, 0xD8, 0xFF, 0xE0])))
        #expect(RemoteImageFetcher.looksLikeImage(Data("RIFF\0\0\0\0WEBPVP8 ".utf8)))
        #expect(!RemoteImageFetcher.looksLikeImage(Data("<!doctype html>".utf8)))
    }
}
