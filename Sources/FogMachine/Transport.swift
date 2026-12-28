import Foundation

/// Moves data between nodes. Fog Machine ships with ``NetworkTransport`` and ``LoopbackTransport``.
///
/// Messages sent over one connection must arrive complete and in order. For each connection, a transport must
/// report `connected` before any `received`, and nothing after `disconnected`. There must be at most one connection
/// to a peer at a time.
public protocol Transport: Sendable {
    var localID: PeerID { get }

    /// Everything that happens on the transport. Consumed once, by the node that owns the transport.
    var events: AsyncStream<TransportEvent> { get }

    func start() async throws
    func stop() async

    /// Sends one message. Returns when the transport is ready to accept more data for this connection, and throws if
    /// it is no longer in use, even if there is a newer one to the same peer.
    func send(_ message: Data, over connection: ConnectionID) async throws

    /// Closes a connection. Does nothing if it is no longer in use.
    func disconnect(_ connection: ConnectionID) async
}

/// Identifies one connection to a peer. A peer that reconnects gets a new one.
public struct ConnectionID: Hashable, Sendable {
    public let peer: PeerID
    /// Tells apart the connections to one peer.
    public let number: Int

    public init(peer: PeerID, number: Int = 0) {
        self.peer = peer
        self.number = number
    }
}

public enum TransportEvent: Sendable {
    case connected(ConnectionID)
    case disconnected(ConnectionID)
    case received(Data, from: ConnectionID)
    case log(String)
}

public enum TransportError: Error, Equatable, Sendable, LocalizedError {
    case notConnected(PeerID)
    case messageTooLarge(bytes: Int, limit: Int)
    case connectionClosed
    case handshakeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected(let peer): "Not connected to \(peer.short)."
        case .messageTooLarge(let bytes, let limit):
            "The message has \(bytes) bytes, but at most \(limit) are allowed. Use a smaller input."
        case .connectionClosed: "The connection was closed."
        case .handshakeFailed(let reason): "Could not connect: \(reason)."
        }
    }

    var isTooLarge: Bool {
        if case .messageTooLarge = self { true } else { false }
    }
}
