import ArgumentParser
import FogMachine
import FogTerrain
import FogTools
import Foundation

struct BenchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bench",
        abstract: "Measure how much faster jobs are with the group than without it.",
        discussion: """
            Runs each job on this Mac alone, then together with the group, and compares the median times. Build with \
            'swift build -c release' for meaningful numbers.
            """
    )

    @Option(help: "How often to run each job.")
    var runs = 3

    @OptionGroup var job: JobOptions

    func validate() throws {
        guard runs > 0 else { throw ValidationError("--runs must be positive.") }
    }

    func run() async throws {
        #if DEBUG
            note("This is a debug build, which is many times slower. Use 'swift run -c release fog bench'.")
        #endif
        let node = try await job.start()
        let (alone, _) = job.group.makeNode(code: nil)
        try await alone.start()

        let grid = Self.terrain(size: 400)
        let center = grid.coordinate(of: GridCell(row: 200, column: 200))
        let sight = LineOfSight(observerHeight: 5, targetHeight: 1.5, range: 15_000)
        func sites(_ candidates: Int) -> SitePlannerTool.Input {
            SitePlannerTool.Input(grid: grid, sight: sight, candidates: candidates)
        }
        func walks(_ walkers: Int) -> SearchAreaTool.Input {
            SearchAreaTool.Input(grid: grid, start: center, model: WalkModel(hours: 6), walkers: walkers)
        }

        let peers = await node.peers
        print(
            "This Mac: \(node.info.slots) slots. Others: \(peers.count), with \(peers.reduce(0) { $0 + $1.slots })."
        )
        print("Job                          Alone      Group    Speedup  Done by others")
        try await measure("Site plan, 20 places", SitePlannerTool(), sites(20), node, alone)
        try await measure("Site plan, 2,000 places", SitePlannerTool(), sites(2000), node, alone)
        try await measure("Site plan, 10,000 places", SitePlannerTool(), sites(10_000), node, alone)
        try await measure("Search area, 10,000 walks", SearchAreaTool(), walks(10_000), node, alone)
        try await measure("Search area, 1,000,000 walks", SearchAreaTool(), walks(1_000_000), node, alone)

        await node.stop()
        await alone.stop()
    }

    private func measure<Tool: FogTool>(
        _ name: String,
        _ tool: Tool,
        _ input: Tool.Input,
        _ node: FogNode,
        _ alone: FogNode
    ) async throws where Tool.Output: Equatable {
        // Take turns, so that both are affected equally if the Mac gets warm or busy.
        var times: (alone: [Double], group: [Double]) = ([], [])
        var others = 0.0
        let hasPeers = await !node.peers.isEmpty
        for _ in 0..<runs {
            let single = try await alone.run(tool, input: input)
            times.alone.append(single.statistics.elapsedSeconds)
            guard hasPeers else { continue }
            let shared = try await node.run(tool, input: input)
            times.group.append(shared.statistics.elapsedSeconds)
            let own = shared.statistics.contributions[node.info.id]?.pieces ?? 0
            others += 1 - Double(own) / Double(shared.statistics.pieces)
            guard single.output == shared.output else {
                throw Failure("\(name): the group's result differs from the one computed alone.")
            }
        }
        let single = Self.median(times.alone)
        var columns = [name.padding(toLength: 28, withPad: " ", startingAt: 0), seconds(single)]
        if hasPeers {
            let shared = Self.median(times.group)
            columns += [
                seconds(shared), Self.pad(format(single / shared, digits: 2) + "x"),
                Self.pad(percent(others / Double(runs)), to: 14),
            ]
        }
        print(columns.joined(separator: " "))
    }

    private func seconds(_ value: Double) -> String { Self.pad(format(value, digits: 3) + " s") }

    private static func pad(_ text: String, to width: Int = 10) -> String {
        String(repeating: " ", count: max(0, width - text.count)) + text
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
    }

    /// Hills and valleys of different sizes, about 34 km across, so that no elevation data is needed.
    private static func terrain(size: Int) -> ElevationGrid {
        var elevations: [Int16] = []
        for row in 0..<size {
            for column in 0..<size {
                let (y, x) = (Double(row), Double(column))
                let mountains = 500 * sin(y / 47 + 1) * cos(x / 61)
                let hills = 120 * sin((x + 2 * y) / 19) + 40 * cos((3 * x - y) / 11)
                elevations.append(Int16(1800 + mountains + hills))
            }
        }
        return ElevationGrid(
            rows: size,
            columns: size,
            north: 40,
            west: -105.5,
            step: 1 / 1200,
            elevations: elevations
        )
    }
}
