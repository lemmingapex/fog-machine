import ArgumentParser
import FogTerrain
import FogTools
import Foundation

/// Where to find elevation data.
struct TileOptions: ParsableArguments {
    @Option(help: ArgumentHelp("The folder with elevation tiles.", valueName: "folder"))
    var tiles: String?

    var directory: URL {
        tiles.map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.applicationSupportDirectory.appending(path: "fog/tiles", directoryHint: .isDirectory)
    }

    var store: TileStore { TileStore(directory: directory) }
}

/// The part of the world a job is about.
struct AreaOptions: ParsableArguments {
    @Option(
        parsing: .unconditional,
        help: ArgumentHelp("The center of the area.", valueName: "latitude,longitude")
    )
    var center: Coordinate

    @Option(
        help: ArgumentHelp(
            "Distance from the center to the edges. Chosen to suit the job by default.",
            valueName: "km"
        )
    )
    var radius: Double?

    @Flag(help: "Keep elevations below zero, for places such as Death Valley. Normally treated as sea.")
    var landBelowSeaLevel = false

    @OptionGroup
    var tiles: TileOptions

    /// - Parameter defaultRadius: Used if none was given, in meters.
    func elevations(defaultRadius: Double) async throws -> ElevationGrid {
        guard let bounds = GeoBounds(center: center, radius: radius.map { $0 * 1000 } ?? defaultRadius) else {
            throw TerrainError.invalidArea
        }
        do {
            return try await tiles.store.elevations(in: bounds, flattensSea: !landBelowSeaLevel)
        } catch TerrainError.missingTiles(let missing) {
            let names = missing.map(\.description).joined(separator: " ")
            throw Failure(
                "No elevation data for this area. Get it with 'fog tiles download \(names)'."
            )
        }
    }
}

struct PlanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "plan",
        abstract: "Find the best places for radios, sensors or lookouts.",
        discussion: "Considers line of sight over terrain only. Buildings and trees are not included."
    )

    @OptionGroup var area: AreaOptions

    @Option(help: "How many sites to pick.")
    var sites = 3

    @Option(help: ArgumentHelp("Height of the antenna or eyes above the ground.", valueName: "m"))
    var height = 5.0

    @Option(help: ArgumentHelp("Height above the ground of what should be seen.", valueName: "m"))
    var targetHeight = 1.5

    @Option(help: ArgumentHelp("How far a site can see.", valueName: "km"))
    var range = 10.0

    @Option(help: "About how many places to consider.")
    var candidates = 1000

    @Option(name: .shortAndLong, help: ArgumentHelp("Save a map of the coverage.", valueName: "file.png"))
    var output: String?

    @OptionGroup var job: JobOptions

    func run() async throws {
        let grid = try await area.elevations(defaultRadius: 6000)
        let sight = LineOfSight(observerHeight: height, targetHeight: targetHeight, range: range * 1000)
        let input = SitePlannerTool.Input(grid: grid, sight: sight, sites: sites, candidates: candidates)
        let plan = try await job.run(SitePlannerTool(), input: input)

        for (index, site) in plan.sites.enumerated() {
            print(
                "\(index + 1). \(describe(site.coordinate))  \(site.elevation) m",
                " covers \(percent(site.coverage)), adds \(percent(site.addedCoverage))"
            )
        }
        print("Together: \(percent(plan.coverage)) of the area, from \(plan.candidates) places considered")
        if let output { try write(plan.picture(of: grid), to: output) }
    }
}

struct SearchAreaCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search-area",
        abstract: "Estimate where someone on foot could be by now.",
        discussion: """
            A demonstration of distributed simulation. It has not been validated against real searches. Do not use \
            it to decide where to look for someone.
            """
    )

    @OptionGroup var area: AreaOptions

    @Option(
        parsing: .unconditional,
        help: ArgumentHelp(
            "Where the person was last seen. Defaults to the center.",
            valueName: "latitude,longitude"
        )
    )
    var lastSeen: Coordinate?

    @Option(help: "Hours since the person was last seen.")
    var hours = 3.0

    @Option(help: "How many walks to simulate. More give a smoother map.")
    var walkers = 100_000

    @Option(help: "Results with the same seed are identical.")
    var seed: UInt64 = 1

    @Option(name: .shortAndLong, help: ArgumentHelp("Save a heat map.", valueName: "file.png"))
    var output: String?

    @OptionGroup var job: JobOptions

    func run() async throws {
        guard hours > 0, hours <= 240 else { throw ValidationError("--hours must be from 0 to 240.") }
        let model = WalkModel(hours: hours)
        // Leave room around the starting point, which isn't necessarily in the center.
        let offset = lastSeen.map { Geodesy.distance(from: area.center, to: $0) } ?? 0
        let grid = try await area.elevations(defaultRadius: model.suggestedRadius + offset)
        let input = SearchAreaTool.Input(
            grid: grid,
            start: lastSeen ?? area.center,
            model: model,
            walkers: walkers,
            seed: seed
        )
        let result = try await job.run(SearchAreaTool(), input: input)

        func describe(_ distance: Double?) -> String {
            distance.map { "within \(format($0 / 1000, digits: 2)) km" }
                ?? "unknown, because the area is too small"
        }
        print("50% of walkers: \(describe(result.distances.half))")
        print("75% of walkers: \(describe(result.distances.threeQuarters))")
        print("95% of walkers: \(describe(result.distances.most))")
        print("Left the area: \(percent(result.outside))")
        note("Demonstration only. Do not use this to decide where to look for someone.")
        if let output { try write(result.overlay(background: grid), to: output) }
    }
}

struct TilesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tiles",
        abstract: "Manage elevation data.",
        discussion:
            "Tiles cover one square degree and are named after their southwest corner, such as N39W106.",
        subcommands: [List.self, Download.self, Import.self]
    )

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the tiles on this Mac.")
        @OptionGroup var options: TileOptions

        func run() async throws {
            for tile in await options.store.tiles { print(tile) }
        }
    }

    struct Download: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Download tiles from the Terrain Tiles open data set.",
            discussion:
                "This tells the server, hosted by Amazon Web Services, which areas you are interested in."
        )
        @Argument(help: "The tiles to download, such as N39W106.") var tiles: [TileID]
        @OptionGroup var options: TileOptions

        func run() async throws {
            let store = options.store
            for tile in tiles {
                try await store.download(tile)
                print(tile)
            }
        }
    }

    struct Import: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add HGT files that you already have.")
        @Argument(help: "Files named after their tile, such as N39W106.hgt.") var files: [String]
        @OptionGroup var options: TileOptions

        func run() async throws {
            let store = options.store
            for file in files { print(try await store.importTile(from: URL(filePath: file))) }
        }
    }
}
