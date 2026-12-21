import CaptureCore
import Foundation
import Observation

/// Runs the live-updates listener while signed in. The listener reconnects by itself, so
/// waking from sleep needs nothing here; each (re)connect catches up on what was missed.
@MainActor
@Observable
final class RealtimeRunner {
    /// Whether the listener is running (shown in Settings).
    private(set) var isOn = false

    @ObservationIgnored private let tokens: TokenStoring
    @ObservationIgnored private let engine: CaptureEngine
    @ObservationIgnored private let makeListener: () -> RealtimeListening
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runID: UUID?
    /// Listeners stopped but maybe not yet finished (tests wait on them).
    @ObservationIgnored private var stopping: [Task<Void, Never>] = []

    init(tokens: TokenStoring, engine: CaptureEngine, makeListener: @escaping () -> RealtimeListening) {
        self.tokens = tokens
        self.engine = engine
        self.makeListener = makeListener
    }

    /// Starts listening, unless already listening or signed out.
    func start() {
        guard task == nil, tokens.read() != nil else { return }
        let listener = makeListener()
        let engine = self.engine
        let id = UUID()
        runID = id
        isOn = true
        task = Task { [weak self] in
            await listener.run(onEvent: { event in await engine.apply(event) },
                               onConnect: { _ in await engine.catchUp() })
            // Ended: signed out (401) or cancelled. A sign-out and quick sign-in may already
            // have started a newer listener; only clear the handle if it's still this one.
            if self?.runID == id {
                self?.task = nil
                self?.runID = nil
                self?.isOn = false
            }
        }
    }

    func stop() {
        if let task { stopping.append(task) }
        task?.cancel()
        task = nil
        runID = nil
        isOn = false
    }

    /// Waits until every listener `stop()` cancelled has finished (tests only).
    func waitForListenerExit() async {
        while !stopping.isEmpty {
            await stopping.removeFirst().value
        }
    }
}
