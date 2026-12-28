import Foundation
import Testing

@testable import FogMachine

@Suite(.timeLimit(.minutes(3)))
struct FogNodeTests {
    let network = LoopbackNetwork()
    let keeper = NodeKeeper()

    private func startNode(
        _ name: String,
        _ tools: [any FogTool] = [SumTool()],
        slots: Int = 2,
        latency: Duration = .zero
    ) async throws -> FogNode {
        let node = FogNode(
            name: name,
            transport: network.makeTransport(latency: latency),
            tools: tools,
            slots: slots
        )
        keeper.keep(node)
        try await node.start()
        return node
    }

    private func waitForPeers(_ node: FogNode, _ count: Int) async throws {
        try await eventually("\(count) peers") { await node.peers.count == count }
    }

    @Test func runsAloneWithoutPeers() async throws {
        let node = try await startNode("solo")
        let result = try await node.run(SumTool(), input: 1000)
        #expect(result.output == SumTool.expected(1000))
        #expect(result.statistics.pieces == 100)
        #expect(result.statistics.contributions[node.info.id]?.pieces == 100)
    }

    @Test func runsAnEmptyJob() async throws {
        let node = try await startNode("solo")
        #expect(try await node.run(SumTool(), input: 0).output == 0)
    }

    @Test func sharesWorkWithPeers() async throws {
        let tool = SumTool(delay: .milliseconds(5))
        let a = try await startNode("a", [tool])
        let b = try await startNode("b", [tool])
        let c = try await startNode("c", [tool])
        try await waitForPeers(a, 2)
        let result = try await a.run(tool, input: 1000)
        #expect(result.output == SumTool.expected(1000))
        #expect(result.statistics.contributions.count == 3)
        #expect(result.statistics.contributions.values.map(\.pieces).reduce(0, +) == 100)
        #expect(result.statistics.contributions[b.info.id]?.name == "b")
        #expect(result.statistics.contributions[c.info.id] != nil)
    }

    @Test func fastPeersDoMore() async throws {
        let a = try await startNode("a", slots: 1)
        let fast = try await startNode("fast", [SumTool(delay: .milliseconds(2))])
        // Much slower, because a busy machine can turn the other delays into tens of milliseconds.
        let slow = try await startNode("slow", [SumTool(delay: .milliseconds(500))])
        try await waitForPeers(a, 2)
        let result = try await a.run(SumTool(delay: .milliseconds(30)), input: 1000)
        let pieces = result.statistics.contributions.mapValues(\.pieces)
        #expect(result.output == SumTool.expected(1000))
        #expect(pieces[fast.info.id, default: 0] > 2 * pieces[slow.info.id, default: 0])
    }

    @Test func respectsTheToolsConcurrencyLimit() async throws {
        let gauges = [Gauge(), Gauge(), Gauge()]
        let a = try await startNode("a", [CrowdedTool(gauge: gauges[0])], slots: 8)
        let b = try await startNode("b", [CrowdedTool(gauge: gauges[1])], slots: 8)
        _ = try await startNode("c", [CrowdedTool(gauge: gauges[2])], slots: 8)
        try await waitForPeers(a, 2)
        try await waitForPeers(b, 2)
        // Two jobs at once, because the limit applies to the device and not to each job.
        async let first = a.run(CrowdedTool(gauge: gauges[0]), input: 60).output
        async let second = b.run(CrowdedTool(gauge: gauges[1]), input: 60).output
        #expect(try await first == 60)
        #expect(try await second == 60)
        #expect(gauges.map(\.highest) == [2, 2, 2])
    }

    @Test func survivesPeerLeavingMidJob() async throws {
        let started = Counter()
        let a = try await startNode("a")
        let b = try await startNode("b", [SumTool(delay: .seconds(60), processed: started)])
        try await waitForPeers(a, 1)
        async let result = a.run(SumTool(delay: .milliseconds(20)), input: 500)
        try await eventually("b is working") { started.value > 0 }
        await b.stop()
        #expect(try await result.output == SumTool.expected(500))
        #expect(await a.peers.isEmpty)
    }

    @Test func finishesDespiteHangingPeers() async throws {
        let a = try await startNode("a")
        for name in ["b", "c", "d"] { _ = try await startNode(name, [SumTool(delay: .seconds(600))]) }
        try await waitForPeers(a, 3)
        let result = try await a.run(SumTool(delay: .milliseconds(5)), input: 400)
        #expect(result.output == SumTool.expected(400))
        #expect(result.statistics.contributions.count == 1)
    }

    @Test func retriesPiecesThatFailOnPeers() async throws {
        let a = try await startNode("a")
        _ = try await startNode("broken", [SumTool(fails: true)])
        try await waitForPeers(a, 1)
        let result = try await a.run(SumTool(delay: .milliseconds(2)), input: 500)
        #expect(result.output == SumTool.expected(500))
    }

    @Test func reportsLocalToolErrors() async throws {
        let a = try await startNode("a")
        await #expect(throws: SumTool.Failure.self) {
            try await a.run(SumTool(fails: true), input: 100)
        }
    }

    @Test func ignoresPeersWithAnotherToolVersion() async throws {
        let a = try await startNode("a")
        _ = try await startNode("b", [OtherVersionTool()])
        try await waitForPeers(a, 1)
        let result = try await a.run(SumTool(delay: .milliseconds(1)), input: 200)
        #expect(result.output == SumTool.expected(200))
        #expect(result.statistics.contributions.count == 1)
    }

    @Test func letsLatecomersHelp() async throws {
        let tool = SumTool(delay: .milliseconds(20))
        let a = try await startNode("a", slots: 1)
        async let result = a.run(tool, input: 1000)
        try await Task.sleep(for: .milliseconds(50))
        let late = try await startNode("late", [tool])
        let contributions = try await result.statistics.contributions
        #expect(
            contributions[late.info.id, default: .init(name: "", pieces: 0, computeSeconds: 0)].pieces > 0
        )
    }

    @Test func cancellationStopsPeersToo() async throws {
        let processed = Counter()
        let a = try await startNode("a")
        _ = try await startNode("b", [SumTool(delay: .milliseconds(10), processed: processed)])
        try await waitForPeers(a, 1)
        let job = Task { try await a.run(SumTool(delay: .milliseconds(10)), input: 100_000) }
        try await eventually("b is working") { processed.value > 3 }
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        try await Task.sleep(for: .milliseconds(100))
        let count = processed.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(processed.value == count)
    }

    @Test func stoppingEndsRunningJobs() async throws {
        let a = try await startNode("a")
        let job = Task { try await a.run(SumTool(delay: .seconds(60)), input: 100) }
        try await Task.sleep(for: .milliseconds(50))
        await a.stop()
        await #expect(throws: FogError.notRunning) { try await job.value }
        await #expect(throws: FogError.notRunning) { try await a.run(SumTool(), input: 1) }
    }

    @Test func runsJobsFromSeveralNodesAtOnce() async throws {
        let tool = SumTool(delay: .milliseconds(1))
        let nodes = [try await startNode("a", [tool]), try await startNode("b", [tool])]
        try await waitForPeers(nodes[0], 1)
        try await waitForPeers(nodes[1], 1)
        try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            for index in 0..<10 {
                let node = nodes[index % 2]
                let input = 100 + index * 37
                group.addTask { (input, try await node.run(tool, input: input).output) }
            }
            for try await (input, output) in group { #expect(output == SumTool.expected(input)) }
        }
    }

    @Test func reportsProgress() async throws {
        let a = try await startNode("a")
        let calls = Counter()
        _ = try await a.run(SumTool(), input: 100) { progress in
            calls.increment()
            #expect(progress.totalPieces == 10)
            #expect(progress.finishedPieces == calls.value)
            #expect(progress.piecesByPeer.values.reduce(0, +) == progress.finishedPieces)
        }
        #expect(calls.value == 10)
    }

    @Test func disconnectsPeersThatSendGarbage() async throws {
        let a = try await startNode("a")
        let intruder = network.makeTransport()
        try await intruder.start()
        let events = await a.events()
        try await intruder.send(Data("garbage".utf8), over: ConnectionID(peer: a.info.id))
        for await event in events {
            if case .log(let text) = event, text.contains("invalid message") { break }
        }
        try await eventually("intruder is disconnected") {
            (try? await intruder.send(Data(), over: ConnectionID(peer: a.info.id))) == nil
        }
        #expect(try await a.run(SumTool(), input: 100).output == SumTool.expected(100))
    }

    @Test func rejectsWorkBeforeIntroduction() async throws {
        let processed = Counter()
        let a = try await startNode("a", [SumTool(processed: processed)])
        let intruder = network.makeTransport()
        try await intruder.start()
        let job = JobID()
        for message in [
            Message.jobStart(job: job, tool: SumTool.id, input: try WireCoder.encode(10)),
            Message.work(
                job: job,
                piece: 0,
                payload: try WireCoder.encode(SumTool.Piece(lower: 0, upper: 10))
            ),
        ] {
            try? await intruder.send(try WireCoder.encode(message), over: ConnectionID(peer: a.info.id))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(processed.value == 0)
    }

    @Test func failuresOnAnOldConnectionDontAffectItsReplacement() async throws {
        let transport = ReplacingTransport()
        let node = FogNode(name: "a", transport: transport, tools: [SumTool()])
        keeper.keep(node)
        try await node.start()
        let old = ConnectionID(peer: PeerID(), number: 1)
        let new = ConnectionID(peer: old.peer, number: 2)
        transport.failing = old
        transport.report(.connected(old))
        transport.report(.connected(new))
        let info = PeerInfo(id: old.peer, name: "b", system: "", slots: 1, tools: [])
        // Late events of the old connection must be ignored as well.
        transport.report(.received(Data("garbage".utf8), from: old))
        transport.report(.disconnected(old))
        transport.report(.received(try WireCoder.encode(Message.hello(info)), from: new))
        try await eventually("introduced") { await node.peers.map(\.name) == ["b"] }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await node.peers.map(\.name) == ["b"])
        #expect(!transport.disconnected.contains(new))
    }

    @Test func survivesInvalidResults() async throws {
        let a = try await startNode("a", slots: 1)
        let liar = network.makeTransport()
        let info = PeerInfo(id: liar.localID, name: "liar", system: "", slots: 4, tools: [SumTool.id])
        let answering = Task {
            for await event in liar.events {
                switch event {
                case .connected(let connection):
                    try await liar.send(try WireCoder.encode(Message.hello(info)), over: connection)
                case .received(let data, let connection):
                    guard case .work(let job, let piece, _) = try WireCoder.decode(Message.self, from: data)
                    else {
                        continue
                    }
                    for piece in [piece, -1, 9999] {
                        let reply = Message.result(
                            job: job,
                            piece: piece,
                            payload: Data("no".utf8),
                            seconds: 0
                        )
                        try await liar.send(try WireCoder.encode(reply), over: connection)
                    }
                default: break
                }
            }
        }
        try await liar.start()
        try await waitForPeers(a, 1)
        let result = try await a.run(SumTool(delay: .milliseconds(1)), input: 300)
        #expect(result.output == SumTool.expected(300))
        answering.cancel()
    }

    @Test func leavesTheNetworkWhenDeallocated() async throws {
        let a = try await startNode("a")
        var forgotten: FogNode? = FogNode(name: "b", transport: network.makeTransport(), tools: [SumTool()])
        try await forgotten?.start()
        try await waitForPeers(a, 1)
        forgotten = nil
        try await waitForPeers(a, 0)
    }

    @Test func announcesPeers() async throws {
        let a = try await startNode("a")
        let events = await a.events()
        let b = try await startNode("b")
        var iterator = events.makeAsyncIterator()
        guard case .peerConnected(let joined) = await iterator.next() else { throw TimedOut() }
        #expect(joined == b.info)
        await b.stop()
        guard case .peerDisconnected(let left) = await iterator.next() else { throw TimedOut() }
        #expect(left == b.info)
    }
}
