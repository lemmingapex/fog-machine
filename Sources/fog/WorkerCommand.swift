import ArgumentParser
import FogMachine
import Foundation

struct WorkerCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "worker",
        abstract: "Help other devices in the group until stopped."
    )

    @OptionGroup var group: GroupOptions

    func run() async throws {
        guard let code = try group.groupCode() else {
            throw Failure(
                "Set \(GroupOptions.variable) to the code of the group to join. Create one with 'fog group new'."
            )
        }
        let (node, transport) = group.makeNode(code: code)
        let events = await node.events()
        try await node.start()
        let port = await transport?.port.map(String.init) ?? "unknown"
        note(
            "\(node.info.name) is ready on port \(port), with \(node.info.slots) slots. Press Control-C to stop."
        )

        // Leave the group properly, so that others don't have to wait to find out.
        let interrupted = Self.interruptions()
        let stopping = Task {
            for await _ in interrupted { break }
            await node.stop()
        }
        for await event in events {
            switch event {
            case .peerConnected(let peer): note("+ \(peer.name) (\(peer.system), \(peer.slots) slots)")
            case .peerDisconnected(let peer): note("- \(peer.name)")
            case .log(let message): note("  \(message)")
            }
        }
        stopping.cancel()
    }

    private static func interruptions() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let sources = [SIGINT, SIGTERM].map { signalNumber in
                signal(signalNumber, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
                source.setEventHandler { continuation.yield() }
                source.resume()
                return source
            }
            continuation.onTermination = { _ in for source in sources { source.cancel() } }
        }
    }
}
