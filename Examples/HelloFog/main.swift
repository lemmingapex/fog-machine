import FogMachine
import Foundation

/// Counts prime numbers, one range at a time.
struct PrimeCounter: FogTool {
    static let id = ToolID("prime-counter")

    func split(_ limit: Int, into pieces: Int) -> [Range<Int>] {
        let size = max(1, limit / pieces)
        return stride(from: 0, to: limit, by: size).map { $0..<min($0 + size, limit) }
    }

    func process(_ range: Range<Int>, input: Int) -> Int {
        range.count { number in
            number >= 2
                && !stride(from: 2, through: Int(Double(number).squareRoot()), by: 1).contains {
                    number % $0 == 0
                }
        }
    }

    func merge(_ counts: [Int], input: Int) -> Int { counts.reduce(0, +) }
}

// Every device in the group needs the same code. Start this once without a code, and on other Macs with it.
let sharedCode = ProcessInfo.processInfo.environment["FOG_GROUP"].flatMap { GroupCode($0) }
let code = sharedCode ?? GroupCode()

let transport = NetworkTransport(.init(groupCode: code))
let node = FogNode(name: Host.current().localizedName ?? "Mac", transport: transport, tools: [PrimeCounter()])
try await node.start()

if sharedCode == nil {
    print(
        "To help, run this on another Mac or in another window:\n\n  FOG_GROUP=\(code.text) swift run HelloFog\n"
    )
    print("Then press Return to start.")
    _ = readLine()

    let result = try await node.run(PrimeCounter(), input: 5_000_000)
    print("Found \(result.output) prime numbers in \(result.statistics.elapsedSeconds) seconds.")
    for helper in result.statistics.contributions.values {
        print("  \(helper.name): \(helper.pieces) pieces")
    }
    await node.stop()
} else {
    print("Helping. Press Control-C to stop.")
    for await event in await node.events() {
        if case .peerConnected(let peer) = event { print("Connected to \(peer.name).") }
    }
}
