import Foundation
import Synchronization
import Testing

@testable import FogMachine

/// Sums a range of integers. Each instance can be made slow or faulty, to imitate different devices.
struct SumTool: FogTool {
    struct Piece: Codable { let lower: Int, upper: Int }
    struct Failure: Error {}

    static let id = ToolID("test.sum")
    var delay: Duration = .zero
    var fails = false
    var processed: Counter?

    func split(_ input: Int, into pieces: Int) -> [Piece] {
        stride(from: 0, to: input, by: 10).map { Piece(lower: $0, upper: min($0 + 10, input)) }
    }

    func process(_ work: Piece, input: Int) async throws -> Int {
        processed?.increment()
        if delay > .zero { try await Task.sleep(for: delay) }
        if fails { throw Failure() }
        return (work.lower..<work.upper).reduce(0, +)
    }

    func merge(_ partials: [Int], input: Int) -> Int { partials.reduce(0, +) }

    static func expected(_ input: Int) -> Int { input * (input - 1) / 2 }
}

struct OtherVersionTool: FogTool {
    static let id = ToolID("test.sum", version: 2)
    func split(_ input: Int, into pieces: Int) -> [Int] { [input] }
    func process(_ work: Int, input: Int) -> Int { -1 }
    func merge(_ partials: [Int], input: Int) -> Int { -1 }
}

/// Records how many pieces were processed at the same time.
struct CrowdedTool: FogTool {
    static let id = ToolID("test.crowded")
    static let maximumConcurrency: Int? = 2
    let gauge: Gauge

    func split(_ input: Int, into pieces: Int) -> [Int] { Array(0..<input) }

    func process(_ work: Int, input: Int) async throws -> Int {
        gauge.enter()
        defer { gauge.leave() }
        try await Task.sleep(for: .milliseconds(10))
        return 1
    }

    func merge(_ partials: [Int], input: Int) -> Int { partials.count }
}

final class Gauge: Sendable {
    private let state = Mutex((current: 0, highest: 0))
    var highest: Int { state.withLock { $0.highest } }
    func enter() {
        state.withLock {
            $0.current += 1
            $0.highest = max($0.highest, $0.current)
        }
    }
    func leave() { state.withLock { $0.current -= 1 } }
}

final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

/// Keeps nodes alive for the duration of a test. A node leaves the network when it is deallocated.
final class NodeKeeper: Sendable {
    private let nodes = Mutex<[FogNode]>([])
    func keep(_ node: FogNode) { nodes.withLock { $0.append(node) } }
}

struct TimedOut: Error {}

/// Polls until the condition holds. Fails the test if that takes too long.
func eventually(
    _ comment: Comment,
    within limit: Duration = .seconds(30),
    _ condition: () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + limit
    while await !condition() {
        if ContinuousClock.now > deadline {
            Issue.record("Timed out waiting: \(comment)")
            throw TimedOut()
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Reports whatever a test tells it to. Sending over one of the connections can be made to fail after a moment.
final class ReplacingTransport: Transport {
    let localID = PeerID()
    let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    private let state = Mutex((failing: ConnectionID?.none, disconnected: [ConnectionID]()))

    init() { (events, continuation) = AsyncStream.makeStream() }

    var failing: ConnectionID? {
        get { state.withLock { $0.failing } }
        set { state.withLock { $0.failing = newValue } }
    }
    var disconnected: [ConnectionID] { state.withLock { $0.disconnected } }

    func report(_ event: TransportEvent) { continuation.yield(event) }
    func start() async throws {}
    func stop() async {}
    func disconnect(_ connection: ConnectionID) async {
        state.withLock { $0.disconnected.append(connection) }
    }

    func send(_ message: Data, over connection: ConnectionID) async throws {
        guard connection == failing else { return }
        try? await Task.sleep(for: .milliseconds(20))
        throw TransportError.connectionClosed
    }
}
