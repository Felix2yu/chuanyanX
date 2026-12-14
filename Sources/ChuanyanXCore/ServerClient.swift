import Foundation

/// What the coordinator needs from a transport, so the ntfy line format and the
/// 传言 v1 hub can be swapped per server without the rest of the app knowing which
/// one is running.
///
/// `NtfyClient` already has exactly this shape (its `events` is `nonisolated`, the
/// commands are actor-isolated, which satisfies the `async` requirements).
protocol ServerClient: Sendable {
    var events: AsyncStream<NtfyClientEvent> { get }
    func connect() async
    func disconnect() async
    func updateAuthToken(_ token: String?) async
}

extension NtfyClient: ServerClient {}
