import Foundation
import Network
import Security
import Testing

@testable import FogMachine

/// Uses real encrypted connections, but only on this machine and without Bonjour, so that the results don't
/// depend on the network.
@Suite(.timeLimit(.minutes(1)))
struct NetworkTransportTests {
    let keeper = NodeKeeper()

    private func startNode(
        _ name: String,
        code: GroupCode,
        connectingTo ports: [UInt16] = [],
        port: UInt16? = nil,
        tool: any FogTool = SumTool(delay: .milliseconds(3)),
        maximumMessageSize: Int = 64 << 20
    ) async throws -> (node: FogNode, port: UInt16) {
        var configuration = NetworkTransport.Configuration(groupCode: code)
        configuration.discoversPeers = false
        configuration.usesPeerToPeerWiFi = false
        configuration.port = port
        configuration.maximumMessageSize = maximumMessageSize
        configuration.addresses = ports.map { NetworkTransport.Address(host: "127.0.0.1", port: $0) }
        let transport = NetworkTransport(configuration)
        let node = FogNode(name: name, transport: transport, tools: [tool], slots: 2)
        keeper.keep(node)
        try await node.start()
        return (node, try #require(await transport.port))
    }

    @Test func sharesWorkOverTheNetwork() async throws {
        let code = GroupCode()
        let a = try await startNode("a", code: code)
        let b = try await startNode("b", code: code, connectingTo: [a.port])
        let c = try await startNode("c", code: code, connectingTo: [a.port])
        try await eventually("two peers") { await a.node.peers.count == 2 }
        let result = try await a.node.run(SumTool(delay: .milliseconds(3)), input: 2000)
        #expect(result.output == SumTool.expected(2000))
        #expect(result.statistics.contributions[b.node.info.id] != nil)
        #expect(result.statistics.contributions[c.node.info.id] != nil)
        await b.node.stop()
        try await eventually("one peer") { await a.node.peers.count == 1 }
    }

    @Test func refusesOtherGroups() async throws {
        let a = try await startNode("a", code: GroupCode())
        let events = await a.node.events()
        let stranger = try await startNode("stranger", code: GroupCode(), connectingTo: [a.port])
        for await event in events {
            if case .log(let text) = event, text.contains("different group code") { break }
        }
        #expect(await a.node.peers.isEmpty)
        #expect(await stranger.node.peers.isEmpty)
    }

    @Test func refusesUnencryptedConnections() async throws {
        let a = try await startNode("a", code: GroupCode())
        let events = await a.node.events()
        let connection = NWConnection(
            host: "127.0.0.1",
            port: try #require(NWEndpoint.Port(rawValue: a.port)),
            using: .tcp
        )
        connection.start(queue: .global())
        connection.send(content: Data("GET / HTTP/1.1\r\n\r\n".utf8), completion: .idempotent)
        for await event in events {
            if case .log(let text) = event, text.contains("No connection") { break }
        }
        #expect(await a.node.peers.isEmpty)
        connection.cancel()
    }

    @Test func keepsOneConnectionWhenBothSidesConnect() async throws {
        let code = GroupCode()
        let reserved = try await startNode("reserve", code: code)
        await reserved.node.stop()
        let a = try await startNode("a", code: code, connectingTo: [reserved.port])
        let b = try await startNode("b", code: code, connectingTo: [a.port], port: reserved.port)
        try await eventually("a sees b") { await a.node.peers.map(\.name) == ["b"] }
        try await eventually("b sees a") { await b.node.peers.map(\.name) == ["a"] }
        // Wait for any second connection to be resolved, and check that the survivor works.
        try await Task.sleep(for: .seconds(1))
        try await eventually("still connected") {
            let peers = await (a.node.peers.count, b.node.peers.count)
            return peers == (1, 1)
        }
        let result = try await b.node.run(SumTool(delay: .milliseconds(3)), input: 1000)
        #expect(result.output == SumTool.expected(1000))
        #expect(result.statistics.contributions.count == 2)
    }

    @Test func bothSidesPreferTheSameConnection() {
        let first = ConnectionRank(isOpenedByLowerID: true, dial: 1)
        let second = ConnectionRank(isOpenedByLowerID: true, dial: 2)
        let other = ConnectionRank(isOpenedByLowerID: false, dial: 9)
        // Whatever the order in which they became ready.
        for connections in [[first, second, other], [second, other, first], [other, second, first]] {
            #expect(connections.max() == second)
        }
        #expect(!(first < first))
    }

    /// Happens when a device is found with Bonjour and also given by its address.
    @Test func keepsOneConnectionWhenOneSideConnectsTwice() async throws {
        // Which connection is ready first, and which node has the lower identifier, differs each time.
        for _ in 0..<5 {
            let code = GroupCode()
            let a = try await startNode("a", code: code)
            let b = try await startNode("b", code: code, connectingTo: Array(repeating: a.port, count: 8))
            // Wait for all connections, and check that the survivor stays.
            try await Task.sleep(for: .milliseconds(300))
            let events = await b.node.events()
            try await eventually("connected") {
                let peers = await (a.node.peers.count, b.node.peers.count)
                return peers == (1, 1)
            }
            let result = try await a.node.run(SumTool(delay: .milliseconds(3)), input: 2000)
            #expect(result.output == SumTool.expected(2000))
            #expect(result.statistics.contributions.count == 2)
            await b.node.stop()
            for await event in events {
                if case .log(let text) = event { Issue.record("Unexpected: \(text)") }
            }
            await a.node.stop()
        }
    }

    @Test func nothingContinuesWhenStoppedWhileStarting() async throws {
        for delay in 0..<10 {
            var configuration = NetworkTransport.Configuration(groupCode: GroupCode())
            configuration.usesPeerToPeerWiFi = false
            // Nobody answers there, so it would try again and again.
            configuration.addresses = [.init(host: "127.0.0.1", port: 9)]
            let transport = NetworkTransport(configuration)
            let start = Task { try await transport.start() }
            try await Task.sleep(for: .microseconds(delay * 200))
            await transport.stop()
            _ = await start.result
            try await eventually("everything ended") { await !transport.isActive }
        }
    }

    @Test func reconnectsWhenAPeerReturns() async throws {
        let code = GroupCode()
        let a = try await startNode("a", code: code)
        let b = try await startNode("b", code: code, connectingTo: [a.port])
        try await eventually("connected") { await b.node.peers.count == 1 }
        await a.node.stop()
        try await eventually("disconnected") { await b.node.peers.isEmpty }
        let returned = try await startNode("a again", code: code, port: a.port)
        try await eventually("reconnected", within: .seconds(15)) {
            await b.node.peers.map(\.name) == ["a again"]
        }
        #expect(await returned.node.peers.count == 1)
    }

    @Test func finishesWhenInputIsTooLargeToSend() async throws {
        let code = GroupCode()
        let limit = 2000
        let a = try await startNode("a", code: code, maximumMessageSize: limit)
        _ = try await startNode("b", code: code, connectingTo: [a.port], maximumMessageSize: limit)
        try await eventually("connected") { await a.node.peers.count == 1 }
        let events = await a.node.events()
        let output = try await a.node.run(CountTool(), input: Data(repeating: 1, count: 3 * limit)).output
        #expect(output == 3 * limit)
        for await event in events {
            if case .log(let text) = event, text.contains("messageTooLarge") { break }
        }
        #expect(await a.node.peers.count == 1, "the connection itself is still good")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(work: 3000, result: 10), (work: 10, result: 3000)])
    func otherDevicesTakeOverPiecesThatAreTooLargeToSend(size: (work: Int, result: Int)) async throws {
        let code = GroupCode()
        let tool = PayloadTool(workSize: size.work, resultSize: size.result)
        let a = try await startNode("a", code: code, tool: tool, maximumMessageSize: 2000)
        _ = try await startNode(
            "b",
            code: code,
            connectingTo: [a.port],
            tool: tool,
            maximumMessageSize: 2000
        )
        try await eventually("connected") { await a.node.peers.count == 1 }
        let events = await a.node.events()
        let result = try await a.node.run(tool, input: 12)
        #expect(result.output == 12 * size.result)
        #expect(result.statistics.contributions.count == 1)
        for await event in events {
            if case .log(let text) = event, text.contains("could not process piece") { break }
        }
        #expect(await a.node.peers.count == 1, "the connection itself is still good")
    }

    @Test func encryptsWithForwardSecrecy() async throws {
        let code = GroupCode()
        var configuration = NetworkTransport.Configuration(groupCode: code)
        configuration.discoversPeers = false
        let server = NetworkTransport(configuration)
        try await server.start()
        configuration.addresses = [.init(host: "127.0.0.1", port: try #require(await server.port))]
        let client = NetworkTransport(configuration)
        try await client.start()
        for await event in client.events {
            if case .connected = event { break }
        }
        let security = try #require(await client.security(of: server.localID))
        #expect(security.version == .TLSv12)
        #expect(security.suite == UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))
        await client.stop()
        await server.stop()
    }
}

/// Counts the bytes of an input that is too large to send.
private struct CountTool: FogTool {
    static let id = SumTool.id
    func split(_ input: Data, into pieces: Int) -> [Int] { Array(repeating: input.count / 20, count: 20) }
    func process(_ work: Int, input: Data) async throws -> Int {
        try await Task.sleep(for: .milliseconds(10))
        return work
    }
    func merge(_ partials: [Int], input: Data) -> Int { partials.reduce(0, +) }
}

/// Pieces and results have a given size.
private struct PayloadTool: FogTool {
    static let id = ToolID("test.payload")
    let workSize: Int
    let resultSize: Int

    func split(_ input: Int, into pieces: Int) -> [Data] {
        Array(repeating: Data(repeating: 1, count: workSize), count: input)
    }
    func process(_ work: Data, input: Int) async throws -> Data {
        try await Task.sleep(for: .milliseconds(10))
        return Data(repeating: 2, count: resultSize)
    }
    func merge(_ partials: [Data], input: Int) -> Int { partials.reduce(0) { $0 + $1.count } }
}
