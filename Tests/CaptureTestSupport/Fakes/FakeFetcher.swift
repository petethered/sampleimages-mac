import Foundation
@testable import CaptureCore

public struct FakeFetcher: RemoteImageFetching {
    public let answers: [String: Result<Data, RemoteImageFetcher.Failure>]
    public init(answers: [String: Result<Data, RemoteImageFetcher.Failure>]) { self.answers = answers }
    public func fetch(_ url: URL) async throws -> Data { try answers[url.absoluteString, default: .failure(.unreachable)].get() }
}
