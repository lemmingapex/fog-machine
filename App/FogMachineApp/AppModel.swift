import FogMachine
import FogTerrain
import FogTools
import Observation
import SwiftUI

/// The state shared by all tabs: this device's place in the group, and its elevation data.
@Observable
final class AppModel {
    struct LogEntry: Identifiable {
        let id = UUID()
        let date = Date()
        let text: String
    }

    private(set) var groupCode: GroupCode?
    private(set) var peers: [PeerInfo] = []
    private(set) var log: [LogEntry] = []
    /// Why this device could not join its group.
    private(set) var connectionProblem: String?
    /// The name others in the group see. Takes effect the next time this device connects.
    var deviceName: String {
        didSet { UserDefaults.standard.set(deviceName, forKey: "deviceName") }
    }

    private(set) var tiles: [TileID] = []
    private(set) var deletableTiles: Set<TileID> = []
    let tileStore: TileStore

    private var node: FogNode?
    private var runningJobs = 0 { didSet { updateIdleTimer() } }
    private var listener: Task<Void, Never>?
    /// Connecting and disconnecting take a moment, and must not overlap.
    private var transition: Task<Void, Never>?

    init() {
        deviceName = UserDefaults.standard.string(forKey: "deviceName") ?? Self.defaultDeviceName
        groupCode = GroupCodeStorage.load()
        let bundled = Bundle.main.url(forResource: "SampleData", withExtension: nil)
        tileStore = TileStore(
            directory: .applicationSupportDirectory.appending(path: "Tiles", directoryHint: .isDirectory),
            bundled: bundled.map { [$0] } ?? []
        )
        #if DEBUG
            // Lets a test join a group without typing.
            if let code = ProcessInfo.processInfo.environment["FOG_GROUP"] { groupCode = GroupCode(code) }
        #endif
    }

    private static var defaultDeviceName: String {
        #if os(macOS)
            Host.current().localizedName ?? "Mac"
        #else
            UIDevice.current.name
        #endif
    }

    // MARK: Group

    func createGroup() { join(GroupCode()) }

    func join(_ code: GroupCode) {
        groupCode = code
        GroupCodeStorage.save(code)
        reconnect()
    }

    func leaveGroup() {
        groupCode = nil
        GroupCodeStorage.save(nil)
        reconnect()
    }

    func reconnect() {
        disconnect()
        connect()
    }

    /// Joins the group, if there is one. Otherwise, jobs run on this device alone.
    func connect() {
        transition = Task { [previous = transition] in
            await previous?.value
            guard node == nil else { return }
            await startNode()
        }
    }

    func disconnect() {
        transition = Task { [previous = transition] in
            await previous?.value
            listener?.cancel()
            await node?.stop()
            node = nil
            peers = []
            updateIdleTimer()
        }
    }

    private func startNode() async {
        connectionProblem = nil
        if let groupCode {
            let transport = NetworkTransport(NetworkTransport.Configuration(groupCode: groupCode))
            let node = makeNode(transport)
            await listen(to: node)
            do {
                try await node.start()
                self.node = node
                return
            } catch {
                connectionProblem = error.localizedDescription
                listener?.cancel()
            }
        }
        let alone = makeNode(LoopbackNetwork().makeTransport())
        try? await alone.start()
        node = alone
    }

    private func makeNode(_ transport: any Transport) -> FogNode {
        FogNode(
            name: deviceName,
            transport: transport,
            tools: [SitePlannerTool(), SearchAreaTool(), DocumentScanTool()]
        )
    }

    private func listen(to node: FogNode) async {
        let events = await node.events()
        listener = Task {
            for await event in events {
                switch event {
                case .peerConnected(let peer): record("\(peer.name) joined")
                case .peerDisconnected(let peer): record("\(peer.name) left")
                case .log(let message): record(message)
                }
                let current = await node.peers
                guard !Task.isCancelled else { return }
                peers = current
                updateIdleTimer()
            }
        }
    }

    private func record(_ text: String) {
        log.insert(LogEntry(text: text), at: 0)
        if log.count > 200 { log.removeLast() }
    }

    /// Keeps the screen on during jobs and while others may need this device, because iOS stops the app when it locks.
    private func updateIdleTimer() {
        #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = !peers.isEmpty || runningJobs > 0
        #endif
    }

    /// Runs a job together with the group.
    func run<Tool: FogTool>(
        _ tool: Tool,
        input: Tool.Input,
        progress: @escaping @Sendable (JobProgress) -> Void
    ) async throws -> JobResult<Tool.Output> {
        runningJobs += 1
        defer { runningJobs -= 1 }
        await transition?.value
        guard let node else { throw FogError.notRunning }
        return try await node.run(tool, input: input, progress: progress)
    }

    // MARK: Elevation data

    func refreshTiles() async {
        tiles = await tileStore.tiles
        deletableTiles = Set(await tileStore.deletableTiles)
    }

    func missingTiles(for bounds: GeoBounds) -> [TileID] {
        tileStore.tiles(for: bounds).filter { !tiles.contains($0) }
    }
}
