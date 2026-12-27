import ArgumentParser
import FogMachine
import FogTools
import Foundation

/// How to connect to other devices. Shared by all commands that run jobs.
struct GroupOptions: ParsableArguments {
    @Option(help: "The name shown to other devices.")
    var name: String?

    @Option(help: "How many pieces to process at once. Defaults to the number of processor cores.")
    var slots: Int?

    @Option(help: "The port to listen on. Chosen automatically by default.")
    var port: UInt16?

    @Option(
        help: ArgumentHelp(
            "Connect to a device directly. Can be repeated.",
            discussion: "For networks where devices can't discover each other.",
            valueName: "host:port"
        )
    )
    var connect: [String] = []

    @Flag(inversion: .prefixedNo, help: "Find other devices on the local network.")
    var discovery = true

    static let variable = "FOG_GROUP"

    func validate() throws {
        if let slots, !(1...1024).contains(slots) { throw ValidationError("--slots must be from 1 to 1024.") }
        for address in connect where NetworkTransport.Address(address) == nil {
            throw ValidationError("'\(address)' is not an address such as 192.168.1.5:7000.")
        }
    }

    /// The group code from the environment. It isn't an argument, because other users can see those.
    func groupCode() throws -> GroupCode? {
        guard let text = ProcessInfo.processInfo.environment[Self.variable], !text.isEmpty else { return nil }
        guard let code = GroupCode(text) else {
            throw Failure(
                "\(Self.variable) is not a valid group code. Create one with 'fog group new'."
            )
        }
        return code
    }

    /// Creates a node that is part of the group, or works alone if there is none.
    func makeNode(code: GroupCode?) -> (node: FogNode, transport: NetworkTransport?) {
        let tools: [any FogTool] = [SitePlannerTool(), SearchAreaTool(), DocumentScanTool()]
        let name = name ?? Host.current().localizedName ?? "Mac"
        guard let code else {
            let alone = LoopbackNetwork().makeTransport()
            return (FogNode(name: name, transport: alone, tools: tools, slots: slots), nil)
        }
        var configuration = NetworkTransport.Configuration(groupCode: code)
        configuration.port = port
        configuration.addresses = connect.compactMap { NetworkTransport.Address($0) }
        configuration.discoversPeers = discovery
        let transport = NetworkTransport(configuration)
        return (FogNode(name: name, transport: transport, tools: tools, slots: slots), transport)
    }
}

/// Options for commands that start a job and wait for the result.
struct JobOptions: ParsableArguments {
    @OptionGroup(title: "Group options")
    var group: GroupOptions

    @Option(help: "Wait for this many other devices before starting. Others can still join later.")
    var peers: Int?

    @Option(help: ArgumentHelp("How long to wait for other devices.", valueName: "seconds"))
    var timeout: Double = 10

    func validate() throws {
        if let peers, peers < 0 { throw ValidationError("--peers must not be negative.") }
        guard timeout.isFinite, timeout >= 0 else { throw ValidationError("--timeout must not be negative.") }
    }

    /// Runs one job, shows its progress, and reports who did the work.
    func run<Tool: FogTool>(_ tool: Tool, input: Tool.Input) async throws -> Tool.Output {
        let node = try await start()
        let progress = ProgressLine()
        do {
            let result = try await node.run(tool, input: input) { progress.show($0) }
            progress.clear()
            report(result.statistics)
            await node.stop()
            return result.output
        } catch {
            progress.clear()
            await node.stop()
            throw error
        }
    }

    /// Starts a node and waits for others. Continues without them if they don't show up.
    func start() async throws -> FogNode {
        let code = try group.groupCode()
        if code == nil, peers ?? 0 > 0 || !group.connect.isEmpty {
            throw Failure("Set \(GroupOptions.variable) to work with other devices.")
        }
        let (node, _) = group.makeNode(code: code)
        try await node.start()
        guard code != nil else { return node }

        let wanted = peers ?? 1
        let deadline = ContinuousClock.now + .seconds(timeout)
        while await node.peers.count < wanted, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let found = await node.peers
        if found.count < wanted { note("Found \(found.count) of \(wanted) devices. Continuing anyway.") }
        if !found.isEmpty { note("Working with \(found.map(\.name).joined(separator: ", ")).") }
        return node
    }

    private func report(_ statistics: JobStatistics) {
        note("Finished in \(format(statistics.elapsedSeconds, digits: 2)) s.")
        guard statistics.contributions.count > 1 else { return }
        for entry in statistics.contributions.values.sorted(by: { $0.pieces > $1.pieces }) {
            note("  \(entry.name): \(entry.pieces) of \(statistics.pieces) pieces")
        }
    }
}
