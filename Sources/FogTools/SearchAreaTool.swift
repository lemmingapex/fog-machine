import CoreGraphics
import FogMachine
import FogTerrain
import Foundation

/// Estimates where a person on foot could be, some time after they were last seen.
///
/// Simulates a large number of walkers from the last known position and counts where they end up. More walkers give
/// a smoother map. See ``FogTerrain/WalkModel`` for what the simulation does and doesn't consider.
///
/// - Important: This is a demonstration of distributed simulation. It has not been validated against real searches
///   and must not be used to decide where to look for someone.
public struct SearchAreaTool: FogTool {
    public static let id = ToolID("search-area")

    public struct Input: Codable, Sendable {
        public var grid: ElevationGrid
        /// Where the person was last seen.
        public var start: Coordinate
        public var model: WalkModel
        public var walkers: Int
        /// The same seed always gives the same result.
        public var seed: UInt64

        public init(
            grid: ElevationGrid,
            start: Coordinate,
            model: WalkModel,
            walkers: Int = 100_000,
            seed: UInt64 = 1
        ) {
            self.grid = grid
            self.start = start
            self.model = model
            self.walkers = walkers
            self.seed = seed
        }
    }

    public struct Work: Codable, Sendable {
        let first: Int
        let count: Int
    }

    public init() {}

    /// Checked on every device, because the input may come from another one.
    private func validate(_ input: Input) throws -> GridCell {
        guard let start = input.grid.cell(at: input.start) else {
            throw ToolError.invalidInput("the last known position is outside the area")
        }
        guard input.grid.rows > 1, input.grid.columns > 1 else {
            throw ToolError.invalidInput("the area is too small")
        }
        guard (1...1_000_000_000).contains(input.walkers) else {
            throw ToolError.invalidInput("walkers must be from 1 to 1,000,000,000")
        }
        guard input.model.hours > 0, input.model.hours <= 1000, input.model.pace > 0, input.model.pace <= 10
        else {
            throw ToolError.invalidInput("hours must be from 0 to 1000, and pace from 0 to 10")
        }
        return start
    }

    public func split(_ input: Input, into pieces: Int) throws -> [Work] {
        _ = try validate(input)
        let size = max(1, (input.walkers + pieces - 1) / max(1, pieces))
        return stride(from: 0, to: input.walkers, by: size).map {
            Work(first: $0, count: min(size, input.walkers - $0))
        }
    }

    public func process(_ work: Work, input: Input) throws -> HeatMap {
        let start = try validate(input)
        guard (0...input.walkers).contains(work.first), (0...input.walkers).contains(work.count),
            work.first <= input.walkers - work.count
        else { throw ToolError.invalidInput("no such walkers") }
        var map = HeatMap(for: input.grid)
        let end = work.first + work.count
        for first in stride(from: work.first, to: end, by: 100) {
            try Task.checkCancellation()
            input.model.simulate(
                walkers: first..<min(first + 100, end),
                from: start,
                in: input.grid,
                seed: input.seed,
                into: &map
            )
        }
        return map
    }

    public func merge(_ partials: [HeatMap], input: Input) throws -> SearchArea {
        var map = HeatMap(for: input.grid)
        for partial in partials {
            guard map.add(partial) else { throw FogError.invalidPartial }
        }
        return SearchArea(heatMap: map, grid: input.grid, start: input.start)
    }
}

public struct SearchArea: Sendable, Equatable {
    public let heatMap: HeatMap
    /// The area covered by the bins of the heat map.
    public let bounds: GeoBounds?
    /// The share of walkers that left the area. If this is large, use a larger area.
    public let outside: Double
    /// Distances in meters from the last known position within which 50%, 75% and 95% of the walkers remained.
    /// `nil` if too many left the area to tell.
    public let distances: (half: Double?, threeQuarters: Double?, most: Double?)

    init(heatMap: HeatMap, grid: ElevationGrid, start: Coordinate) {
        self.heatMap = heatMap
        let total = Double(max(1, heatMap.total))
        outside = Double(heatMap.outside) / total

        bounds = grid.bounds(rows: heatMap.rows, columns: heatMap.columns, blockSize: heatMap.binSize)
        let binDegrees = Double(heatMap.binSize) * grid.step
        let north = grid.north + grid.step / 2
        let west = grid.west - grid.step / 2

        var byDistance: [(distance: Double, count: Int)] = []
        for row in 0..<heatMap.rows {
            for column in 0..<heatMap.columns where heatMap[row, column] > 0 {
                let center = Coordinate(
                    latitude: north - (Double(row) + 0.5) * binDegrees,
                    longitude: west + (Double(column) + 0.5) * binDegrees
                )
                byDistance.append((Geodesy.distance(from: start, to: center), Int(heatMap[row, column])))
            }
        }
        byDistance.sort { $0.distance < $1.distance }
        func distance(containing share: Double) -> Double? {
            var count = 0
            for entry in byDistance {
                count += entry.count
                if Double(count) >= share * total { return entry.distance }
            }
            return nil
        }
        distances = (distance(containing: 0.5), distance(containing: 0.75), distance(containing: 0.95))
    }

    public static func == (lhs: SearchArea, rhs: SearchArea) -> Bool {
        lhs.heatMap == rhs.heatMap && lhs.bounds == rhs.bounds && lhs.distances == rhs.distances
    }

    /// A see-through heat map. Red marks the smallest area that contains half of the walkers, orange three
    /// quarters, and yellow 95%.
    public func overlay(background: ElevationGrid? = nil) -> CGImage? {
        guard let bounds else { return nil }
        let half = heatMap.densestBins(containing: 0.5)
        let threeQuarters = heatMap.densestBins(containing: 0.75)
        let most = heatMap.densestBins(containing: 0.95)
        return MapImage.render(
            gridRows: heatMap.rows,
            columns: heatMap.columns,
            bounds: bounds,
            background: background
        ) {
            if half[$0] { return MapColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 0.6) }
            if threeQuarters[$0] { return MapColor(red: 1, green: 0.5, blue: 0, alpha: 0.5) }
            if most[$0] { return MapColor(red: 1, green: 0.9, blue: 0.1, alpha: 0.4) }
            return MapColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
    }
}
