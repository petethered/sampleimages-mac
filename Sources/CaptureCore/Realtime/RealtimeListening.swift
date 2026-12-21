/// Listens for changes made elsewhere until signed out or cancelled. `RealtimeClient` is the
/// real one; app tests use a fake.
public protocol RealtimeListening: Sendable {
    func run(onEvent: @escaping @Sendable (RealtimeEvent) async -> Void,
             onConnect: @escaping @Sendable (_ isReconnect: Bool) async -> Void) async
}

extension RealtimeClient: RealtimeListening {}
