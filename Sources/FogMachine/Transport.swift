import Foundation

/// Moves data between nodes. Fog Machine ships with ``NetworkTransport`` and ``LoopbackTransport``.
///
/// Messages sent to one peer must arrive complete and in order. For each peer, a transport must report
/// `connected` before any `received`, and nothing after `disconnected` until the peer connects again.
public protocol Transport: Sendable {
    var localID: PeerID { get }

    /// Everything that happens on the transport. Consumed once, by the node that owns the transport.
    var events: AsyncStream<TransportEvent> { get }

    func start() async throws
    func stop() async

    /// Sends one message. Returns when the transport is ready to accept more data for this peer.
    func send(_ message: Data, to peer: PeerID) async throws

    /// Drops the connection to a peer.
    func disconnect(_ peer: PeerID) async
}

public enum TransportEvent: Sendable {
    case connected(PeerID)
    case disconnected(PeerID)
    case received(Data, from: PeerID)
    case log(String)
}

public enum TransportError: Error, Equatable, Sendable {
    case notConnected(PeerID)
    case messageTooLarge(bytes: Int, limit: Int)
    case connectionClosed
    case handshakeFailed(String)

    var isTooLarge: Bool {
        if case .messageTooLarge = self { true } else { false }
    }
}
