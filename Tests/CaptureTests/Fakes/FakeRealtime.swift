import Foundation
@testable import Capture
@testable import CaptureCore
import CaptureTestSupport

/// A realtime listener that runs until cancelled (signed out) or `endAll()`.
final class FakeRealtime: RealtimeListening, @unchecked Sendable {
    private let state = Locked((runs: 0, cancelled: 0, returned: 0, ended: false, holding: false))
    /// Listeners held after cancelling, waiting for `release()`; guarded by the same lock as `released`.
    private let held = Locked((released: false, waiters: [CheckedContinuation<Void, Never>]()))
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
            // A listener slow to wind down: it returns only once released. A continuation, not a
            // sleep loop: in a cancelled task Task.sleep returns at once, so a loop would spin and
            // starve the thread pool (it hung CI).
            if state.get().holding {
                await withCheckedContinuation { c in
                    held.mutate { h in if h.released { c.resume() } else { h.waiters.append(c) } }
                }
            }
        }
        state.mutate { $0.returned += 1 }
    }

    /// Cancelled listeners keep running until `release()`.
    func holdAfterCancel() { state.mutate { $0.holding = true } }
    func release() {
        let waiters = held.mutate { h -> [CheckedContinuation<Void, Never>] in
            h.released = true
            defer { h.waiters = [] }
            return h.waiters
        }
        for c in waiters { c.resume() }
    }

    /// Every running listener returns, as after a 401.
    func endAll() { state.mutate { $0.ended = true } }
}
