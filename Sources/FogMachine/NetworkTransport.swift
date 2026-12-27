import Foundation
import Network
import Security

/// Connects nodes over the local network.
///
/// Nodes with the same ``GroupCode`` find each other with Bonjour and connect directly, over Wi-Fi, Ethernet, or
/// peer-to-peer Wi-Fi when there is no shared network. All traffic is encrypted, and devices without the group
/// code are refused.
///
/// Apps must declare `NSLocalNetworkUsageDescription`, and list ``serviceType`` under `NSBonjourServices`, in
/// their Info.plist.
public actor NetworkTransport: Transport {
    public static let serviceType = "_fogmachine._tcp"

    public struct Configuration: Sendable {
        public var groupCode: GroupCode
        /// Advertise this node and look for others. Turn off to use only `addresses`.
        public var discoversPeers = true
        /// Also use peer-to-peer Wi-Fi. Works without a router, but can slow down other network traffic.
        public var usesPeerToPeerWiFi = true
        /// The port to listen on, or `nil` to let the system choose.
        public var port: UInt16?
        /// Nodes to connect to directly, for networks that block Bonjour.
        public var addresses: [Address] = []
        /// Larger messages are refused, both when sending and receiving.
        public var maximumMessageSize = 64 << 20

        public init(groupCode: GroupCode) { self.groupCode = groupCode }
    }

    /// A host name or IP address, and a port.
    public struct Address: Hashable, Sendable {
        public let host: String
        public let port: UInt16

        public init(host: String, port: UInt16) {
            self.host = host
            self.port = port
        }

        /// Parses text such as `192.168.1.5:7000` or `[fe80::1]:7000`.
        public init?(_ text: String) {
            guard let colon = text.lastIndex(of: ":"), let port = UInt16(text[text.index(after: colon)...])
            else {
                return nil
            }
            var host = text[..<colon]
            if host.hasPrefix("["), host.hasSuffix("]") {
                host = host.dropFirst().dropLast()
            } else if host.contains(":") {
                return nil
            }
            guard !host.isEmpty, port > 0 else { return nil }
            self.init(host: String(host), port: port)
        }
    }

    public nonisolated let localID = PeerID()
    public nonisolated let events: AsyncStream<TransportEvent>
    /// The port this node listens on, once started.
    public private(set) var port: UInt16?

    private let configuration: Configuration
    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let queue = DispatchQueue(label: "FogMachine.network")
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var isStopped = false

    /// The connection in use for each peer.
    private var links: [PeerID: Link] = [:]
    /// Everything that is currently connecting or connected.
    private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Peers that Bonjour currently sees and that this node is responsible for connecting to.
    private var visiblePeers: Set<PeerID> = []
    private var dialing: Set<PeerID> = []

    public init(_ configuration: Configuration) {
        self.configuration = configuration
        (events, continuation) = AsyncStream.makeStream()
    }

    // MARK: Transport

    public func start() async throws {
        guard listener == nil, !isStopped else { return }
        try await listen(on: configuration.port)
        if configuration.discoversPeers { browse() }
        for address in configuration.addresses {
            spawn { await $0.keepConnected(to: address) }
        }
    }

    public func stop() async {
        isStopped = true
        listener?.cancel()
        browser?.cancel()
        for task in tasks.values { task.cancel() }
        for peer in links.keys { drop(peer) }
    }

    public func send(_ message: Data, to peer: PeerID) async throws {
        guard let link = links[peer] else { throw TransportError.notConnected(peer) }
        try await link.send(message)
    }

    public func disconnect(_ peer: PeerID) async { drop(peer) }

    // MARK: Listening

    private func listen(on port: UInt16?) async throws {
        let listener = try NWListener(
            using: parameters(),
            on: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        )
        if configuration.discoversPeers {
            listener.service = NWListener.Service(
                name: localID.description,
                type: Self.serviceType,
                txtRecord: NWTXTRecord(["group": configuration.groupCode.advertisedTag])
            )
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { [weak self] in await self?.accept(connection) }
        }
        let (states, statesContinuation) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { statesContinuation.yield($0) }
        self.listener = listener
        listener.start(queue: queue)

        for await state in states {
            switch state {
            case .ready:
                self.port = listener.port?.rawValue
                spawn { await $0.watch(states) }
                return
            case .failed(let error): throw error
            case .cancelled: throw TransportError.connectionClosed
            default: continue
            }
        }
    }

    /// Listeners can fail later on, for example when the network changes. Replaces them when that happens.
    private func watch(_ states: AsyncStream<NWListener.State>) async {
        for await state in states {
            guard case .failed(let error) = state else { continue }
            log("Stopped listening, trying again: \(error)")
            while !isStopped {
                try? await Task.sleep(for: .seconds(1))
                // Reuse the port, so that peers with a fixed address can reconnect.
                if (try? await listen(on: port)) != nil { return }
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !isStopped else { return connection.cancel() }
        spawn { _ = await $0.serve(connection, dialedByUs: false) }
    }

    // MARK: Discovery

    private func browse() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = configuration.usesPeerToPeerWiFi
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil),
            using: parameters
        )
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { [weak self] in await self?.found(results) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error), .waiting(let error):
                Task { [weak self] in await self?.browsingFailed(error) }
            default: break
            }
        }
        self.browser = browser
        browser.start(queue: queue)
    }

    private func browsingFailed(_ error: NWError) {
        if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
            log("Can't look for devices. Allow local network access in Settings, under Privacy & Security.")
        } else {
            log("Can't look for devices: \(error)")
        }
    }

    private func found(_ results: Set<NWBrowser.Result>) {
        visiblePeers = []
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint,
                let peer = UUID(uuidString: name).map(PeerID.init),
                case .bonjour(let record) = result.metadata,
                record["group"] == configuration.groupCode.advertisedTag,
                // Both sides see each other, but only one needs to connect.
                localID < peer
            else { continue }
            visiblePeers.insert(peer)
            if dialing.insert(peer).inserted {
                spawn { await $0.keepConnected(to: peer, at: result.endpoint) }
            }
        }
    }

    // MARK: Connecting

    private func keepConnected(to peer: PeerID, at endpoint: NWEndpoint) async {
        var delay = Backoff()
        while visiblePeers.contains(peer), !Task.isCancelled {
            if links[peer] == nil {
                let connection = NWConnection(to: endpoint, using: parameters())
                if await serve(connection, dialedByUs: true) != nil { delay = Backoff() }
            }
            try? await Task.sleep(for: delay.next())
        }
        dialing.remove(peer)
    }

    private func keepConnected(to address: Address) async {
        guard let port = NWEndpoint.Port(rawValue: address.port) else { return }
        var delay = Backoff()
        var lastPeer: PeerID?
        while !Task.isCancelled {
            if lastPeer.flatMap({ links[$0] }) == nil {
                let connection = NWConnection(host: .init(address.host), port: port, using: parameters())
                if let peer = await serve(connection, dialedByUs: true) {
                    if peer == localID { return }
                    lastPeer = peer
                    delay = Backoff()
                }
            }
            try? await Task.sleep(for: delay.next())
        }
    }

    private struct Backoff {
        private var seconds = 0.5
        mutating func next() -> Duration {
            defer { seconds = min(seconds * 2, 10) }
            return .seconds(seconds)
        }
    }

    // MARK: Connections

    private struct Handshake: Codable {
        static let currentVersion = 1
        let version: Int
        let peer: PeerID
    }

    /// Looks after a connection until it closes.
    ///
    /// - Returns: The peer on the other side, or `nil` if the connection could not be established.
    private func serve(_ connection: NWConnection, dialedByUs: Bool) async -> PeerID? {
        let link = Link(
            connection: connection,
            dialedByUs: dialedByUs,
            maximumMessageSize: configuration.maximumMessageSize
        )
        defer { link.close() }
        var decoder = FrameDecoder(maximumFrameSize: configuration.maximumMessageSize)
        let peer: PeerID
        do {
            peer = try await withDeadline(seconds: 10, closing: link) {
                try await link.open(on: queue)
                let handshake = Handshake(version: Handshake.currentVersion, peer: localID)
                try await link.send(try WireCoder.encode(handshake))
                let reply = try WireCoder.decode(Handshake.self, from: try await link.receive(&decoder))
                guard reply.version == Handshake.currentVersion else {
                    throw TransportError.handshakeFailed("incompatible version \(reply.version)")
                }
                return reply.peer
            }
        } catch {
            if !Task.isCancelled { log("No connection with \(connection.endpoint): \(Self.describe(error))") }
            return nil
        }
        guard peer != localID, adopt(link, for: peer) else { return peer }

        do {
            while true {
                let message = try await link.receive(&decoder)
                // Another connection to the same peer may have taken over in the meantime.
                guard links[peer] === link else { break }
                continuation.yield(.received(message, from: peer))
            }
        } catch {
            if case TransportError.messageTooLarge = error {
                log("Closing connection to \(peer.short): \(error)")
            }
        }
        if links[peer] === link { drop(peer) }
        return peer
    }

    /// Decides whether to use a new connection.
    ///
    /// Two nodes can end up connecting to each other at the same time. Both must keep the same connection, so the
    /// one that was dialed by the node with the lower identifier wins.
    private func adopt(_ link: Link, for peer: PeerID) -> Bool {
        guard !isStopped, !Task.isCancelled else { return false }
        if let current = links[peer] {
            let preferred = localID < peer
            if current.dialedByUs != link.dialedByUs, current.dialedByUs == preferred { return false }
            drop(peer)
        }
        links[peer] = link
        continuation.yield(.connected(peer))
        return true
    }

    private func drop(_ peer: PeerID) {
        guard let link = links.removeValue(forKey: peer) else { return }
        link.close()
        continuation.yield(.disconnected(peer))
    }

    private func withDeadline<Value>(
        seconds: Double,
        closing link: Link,
        _ operation: () async throws -> Value
    ) async throws -> Value {
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            link.close()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler(operation: operation) { link.close() }
    }

    /// How the connection to a peer is protected. Lets tests confirm that encryption is really in effect.
    func security(of peer: PeerID) -> (version: tls_protocol_version_t, suite: UInt16)? {
        guard
            let metadata = links[peer]?.connection.metadata(definition: NWProtocolTLS.definition)
                as? NWProtocolTLS.Metadata
        else { return nil }
        let security = metadata.securityProtocolMetadata
        return (
            sec_protocol_metadata_get_negotiated_tls_protocol_version(security),
            sec_protocol_metadata_get_negotiated_tls_ciphersuite(security).rawValue
        )
    }

    // MARK: Helpers

    private func spawn(_ operation: @escaping @Sendable (NetworkTransport) async -> Void) {
        let id = UUID()
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            await operation(self)
            await self.finished(id)
        }
    }

    private func finished(_ id: UUID) { tasks[id] = nil }

    private func log(_ text: String) { continuation.yield(.log(text)) }

    private static func describe(_ error: any Error) -> String {
        if case NWError.tls(let status) = error {
            return
                "secure connection refused (\(status)). The other device may be using a different group code."
        }
        return String(describing: error)
    }

    private func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = configuration.groupCode.connectionKey.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(configuration.groupCode.advertisedTag.utf8).withUnsafeBytes {
            DispatchData(bytes: $0)
        }
        sec_protocol_options_add_pre_shared_key(options, key as dispatch_data_t, identity as dispatch_data_t)
        // Pre-shared keys need TLS 1.2 here. This suite adds an ephemeral key exchange, so that recorded traffic
        // stays private even if the group code leaks later.
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        if let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256)) {
            sec_protocol_options_append_tls_ciphersuite(options, suite)
        }

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // Notice within about ten seconds when a device goes out of range.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 4
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3

        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = configuration.usesPeerToPeerWiFi
        parameters.allowLocalEndpointReuse = true
        return parameters
    }
}

/// One connection to a peer.
private final class Link: Sendable {
    let connection: NWConnection
    let dialedByUs: Bool
    private let maximumMessageSize: Int

    init(connection: NWConnection, dialedByUs: Bool, maximumMessageSize: Int) {
        self.connection = connection
        self.dialedByUs = dialedByUs
        self.maximumMessageSize = maximumMessageSize
    }

    func open(on queue: DispatchQueue) async throws {
        let (states, continuation) = AsyncStream<NWConnection.State>.makeStream()
        connection.stateUpdateHandler = { continuation.yield($0) }
        connection.start(queue: queue)
        for await state in states {
            switch state {
            case .ready: return
            // "Waiting" means the attempt failed and the system will retry. The caller has its own retry logic.
            case .failed(let error), .waiting(let error): throw error
            case .cancelled: throw TransportError.connectionClosed
            default: continue
            }
        }
        throw CancellationError()
    }

    func close() { connection.cancel() }

    func send(_ message: Data) async throws {
        let frame = try FrameEncoder.encode(message, maximumFrameSize: maximumMessageSize)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(
                content: frame,
                completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            )
        }
    }

    func receive(_ decoder: inout FrameDecoder) async throws -> Data {
        while true {
            if let message = try decoder.next() { return message }
            decoder.append(try await receiveBytes())
        }
    }

    private func receiveBytes() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, _, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? TransportError.connectionClosed)
                }
            }
        }
    }
}
