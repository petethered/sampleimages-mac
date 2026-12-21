import Foundation
@testable import CaptureCore

public final class FakeScripts: ScriptRunning, @unchecked Sendable {
    public let calls = Locked<[String]>([])
    public let reply: String?
    public let delay: Duration
    public let ignoresCancellation: Bool
    public init(reply: String?, delay: Duration = .zero, ignoresCancellation: Bool = false) {
        self.reply = reply; self.delay = delay; self.ignoresCancellation = ignoresCancellation
    }
    public func run(_ source: String, timeout: Duration) async -> String? {
        calls.mutate { $0.append(source) }
        if ignoresCancellation {
            // Like a runner stuck in a system call: cancellation can't end it early.
            let seconds = Double(delay.components.seconds)
            await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { c.resume() } }
        } else if delay > .zero {
            try? await Task.sleep(for: delay)
        }
        return reply
    }
}
