import Foundation
@testable import Capture
@testable import CaptureCore
import CaptureTestSupport

/// A realtime listener that runs until cancelled (signed out) or `endAll()`.
final class FakeRealtime: RealtimeListening, @unchecked Sendable {
    private let state = Locked((runs: 0, cancelled: 0, returned: 0, ended: false, holding: false, released: false))
    var runs: Int { state.get().runs }
    var cancelled: Int { state.get().cancelled }
    /// Runs that have returned to their caller.
    var returned: Int { state.get().returned }

    func run(onEvent: @escaping @Sendable (RealtimeEvent) async -> Void,
             onConnect: @escaping @Sendable (_ isReconnect: Bool) async -> Void) async {
        state.mutate { $0.runs += 1; $0.ended = false }
        while !Task.isCancelled, !state.get().ended {
            try? await Task.sleep(for: .milliseconds(5))
        }
        if Task.isCancelled {
            state.mutate { $0.cancelled += 1 }
            // A listener slow to wind down: it returns only once released.
            while state.get().holding, !state.get().released { try? await Task.sleep(for: .milliseconds(5)) }
        }
        state.mutate { $0.returned += 1 }
    }

    /// Cancelled listeners keep running until `release()`.
    func holdAfterCancel() { state.mutate { $0.holding = true } }
    func release() { state.mutate { $0.released = true } }

    /// Every running listener returns, as after a 401.
    func endAll() { state.mutate { $0.ended = true } }
}
