import Foundation
import Synchronization

/// Connects nodes within one process. Useful for tests and previews.
///
/// ```swift
/// let network = LoopbackNetwork()
/// let a = FogNode(name: "A", transport: network.makeTransport(), tools: [MyTool()])
/// let b = FogNode(name: "B", transport: network.makeTransport(), tools: [MyTool()])
/// ```
public final class LoopbackNetwork: Sendable {
    private let members = Mutex<[PeerID: LoopbackTransport]>([:])

    public init() {}

    /// - Parameter latency: Delay added to every message this transport sends.
    public func makeTransport(latency: Duration = .zero) -> LoopbackTransport {
        LoopbackTransport(network: self, latency: latency)
    }

    fileprivate func join(_ transport: LoopbackTransport) {
        members.withLock { members in
            guard members[transport.localID] == nil else { return }
            for other in members.values {
                other.yield(.connected(ConnectionID(peer: transport.localID)))
                transport.yield(.connected(ConnectionID(peer: other.localID)))
            }
            members[transport.localID] = transport
        }
    }

    fileprivate func leave(_ id: PeerID) {
        members.withLock { members in
            guard let transport = members.removeValue(forKey: id) else { return }
            for other in members.values {
                other.yield(.disconnected(ConnectionID(peer: id)))
                transport.yield(.disconnected(ConnectionID(peer: other.localID)))
            }
        }
    }

    fileprivate func deliver(_ message: Data, from sender: PeerID, to receiver: PeerID) throws {
        try members.withLock { members in
            guard members[sender] != nil, let target = members[receiver] else {
                throw TransportError.notConnected(receiver)
            }
            target.yield(.received(message, from: ConnectionID(peer: sender)))
        }
    }
}

public final class LoopbackTransport: Transport {
    public let localID = PeerID()
    public let events: AsyncStream<TransportEvent>

    private let network: LoopbackNetwork
    private let latency: Duration
    private let continuation: AsyncStream<TransportEvent>.Continuation

    fileprivate init(network: LoopbackNetwork, latency: Duration) {
        self.network = network
        self.latency = latency
        (events, continuation) = AsyncStream.makeStream()
    }

    public func start() async throws { network.join(self) }

    public func stop() async { network.leave(localID) }

    public func send(_ message: Data, over connection: ConnectionID) async throws {
        if latency > .zero { try await Task.sleep(for: latency) }
        try network.deliver(message, from: localID, to: connection.peer)
    }

    /// There are no individual connections to drop, so this removes the peer from the network altogether.
    public func disconnect(_ connection: ConnectionID) async { network.leave(connection.peer) }

    fileprivate func yield(_ event: TransportEvent) { continuation.yield(event) }
}
