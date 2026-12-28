import CoreGraphics
import FogMachine
import FogTerrain
import Foundation

/// Finds the best places for a number of radios, sensors or lookouts, so that together they cover as much of an
/// area as possible.
///
/// The highest point in each part of the area is a candidate. For every candidate, line of sight to thousands of
/// points across the area is computed; this is the expensive part, and is shared among devices. The sites are then
/// picked one at a time, always taking the one that adds the most new coverage. That is not guaranteed to be the
/// best possible combination, but it always covers at least 63% as much as the best one would.
public struct SitePlannerTool: FogTool {
    public static let id = ToolID("site-planner")

    public struct Input: Codable, Sendable {
        public var grid: ElevationGrid
        public var sight: LineOfSight
        /// How many sites to pick.
        public var sites: Int
        /// About how many places to consider.
        public var candidates: Int
        /// About how many points to check for coverage.
        public var targets: Int

        public init(
            grid: ElevationGrid,
            sight: LineOfSight,
            sites: Int = 3,
            candidates: Int = 1000,
            targets: Int = 40_000
        ) {
            self.grid = grid
            self.sight = sight
            self.sites = sites
            self.candidates = candidates
            self.targets = targets
        }
    }

    public struct Partial: Codable, Sendable {
        let candidates: [GridCell]
        /// Which targets each candidate can see.
        let coverage: [Bitmap]
    }

    public init() {}

    /// Checked on every device, because the input may come from another one.
    private func validate(_ input: Input) throws {
        guard input.sites > 0, input.candidates > 0, input.targets > 0, input.sight.range > 0 else {
            throw ToolError.invalidInput("sites, candidates, targets and range must be positive")
        }
    }

    public func split(_ input: Input, into pieces: Int) throws -> [[GridCell]] {
        try validate(input)
        let candidates = Self.candidates(in: input.grid, count: input.candidates)
        let size = max(1, (candidates.count + pieces - 1) / max(1, pieces))
        return stride(from: 0, to: candidates.count, by: size).map {
            Array(candidates[$0..<min($0 + size, candidates.count)])
        }
    }

    public func process(_ work: [GridCell], input: Input) throws -> Partial {
        try validate(input)
        guard work.allSatisfy(input.grid.contains) else {
            throw ToolError.invalidInput("candidate outside the area")
        }
        let targets = TargetGrid(input.grid, count: input.targets).cells
        let coverage = try work.map { candidate in
            try Task.checkCancellation()
            return input.sight.visibility(of: targets, from: candidate, in: input.grid)
        }
        return Partial(candidates: work, coverage: coverage)
    }

    public func merge(_ partials: [Partial], input: Input) throws -> SitePlan {
        let targets = TargetGrid(input.grid, count: input.targets)
        let count = targets.rows * targets.columns
        var remaining: [(cell: GridCell, coverage: Bitmap)] = []
        for partial in partials {
            guard partial.candidates.count == partial.coverage.count,
                partial.candidates.allSatisfy(input.grid.contains),
                partial.coverage.allSatisfy({ $0.count == count })
            else { throw FogError.invalidPartial }
            remaining += zip(partial.candidates, partial.coverage).map { (cell: $0, coverage: $1) }
        }

        var covered = Bitmap(count: count)
        var sitesInView = [Int](repeating: 0, count: count)
        var sites: [SitePlan.Site] = []
        while sites.count < input.sites {
            try Task.checkCancellation()
            let gains = remaining.map { $0.coverage.populationExcluding(covered) }
            // On a tie, take the first, so that the result is always the same.
            guard let gain = gains.max(), gain > 0, let index = gains.firstIndex(of: gain) else { break }
            let (cell, coverage) = remaining.remove(at: index)
            covered.formUnion(coverage)
            for target in 0..<count where coverage.contains(target) { sitesInView[target] += 1 }
            sites.append(
                SitePlan.Site(
                    coordinate: input.grid.coordinate(of: cell),
                    elevation: Int(input.grid[cell]),
                    coverage: Double(coverage.population) / Double(count),
                    addedCoverage: Double(gain) / Double(count)
                )
            )
        }
        return SitePlan(
            sites: sites,
            coverage: Double(covered.population) / Double(count),
            candidates: partials.reduce(0) { $0 + $1.candidates.count },
            rows: targets.rows,
            columns: targets.columns,
            sitesInView: sitesInView,
            bounds: input.grid.bounds(
                rows: targets.rows,
                columns: targets.columns,
                blockSize: targets.spacing
            )
        )
    }

    /// Divides the grid into about as many blocks as requested, and returns the highest cell of each.
    static func candidates(in grid: ElevationGrid, count: Int) -> [GridCell] {
        let side = max(1, Int((Double(grid.rows * grid.columns) / Double(count)).squareRoot().rounded()))
        var result: [GridCell] = []
        for top in stride(from: 0, to: grid.rows, by: side) {
            for left in stride(from: 0, to: grid.columns, by: side) {
                var best = GridCell(row: top, column: left)
                for row in top..<min(top + side, grid.rows) {
                    for column in left..<min(left + side, grid.columns) where grid[row, column] > grid[best] {
                        best = GridCell(row: row, column: column)
                    }
                }
                result.append(best)
            }
        }
        return result
    }
}

/// Evenly spaced cells of an elevation grid.
struct TargetGrid {
    let rows: Int
    let columns: Int
    /// Distance between neighboring targets, in cells of the elevation grid.
    let spacing: Int

    init(_ grid: ElevationGrid, count: Int) {
        spacing = max(1, Int((Double(grid.rows * grid.columns) / Double(count)).squareRoot().rounded(.up)))
        rows = (grid.rows + spacing - 1) / spacing
        columns = (grid.columns + spacing - 1) / spacing
        limits = (grid.rows - 1, grid.columns - 1)
    }

    private let limits: (row: Int, column: Int)

    var cells: [GridCell] {
        (0..<rows).flatMap { row in
            (0..<columns).map { column in
                GridCell(
                    row: min(row * spacing + spacing / 2, limits.row),
                    column: min(column * spacing + spacing / 2, limits.column)
                )
            }
        }
    }
}

public struct SitePlan: Sendable, Equatable {
    public struct Site: Sendable, Hashable {
        public let coordinate: Coordinate
        /// Ground elevation in meters.
        public let elevation: Int
        /// The share of the area this site covers by itself.
        public let coverage: Double
        /// The share of the area that no earlier site covered.
        public let addedCoverage: Double
    }

    /// Best first. Fewer than requested if more sites would not add anything.
    public let sites: [Site]
    /// The share of the area covered by at least one site.
    public let coverage: Double
    /// How many places were considered.
    public let candidates: Int

    /// The points that were checked, row by row from the northwest, with the number of sites that cover each.
    public let rows: Int
    public let columns: Int
    public let sitesInView: [Int]
    public let bounds: GeoBounds?

    /// A see-through picture of the coverage. Green is covered by one site and blue by several.
    public func overlay(background: ElevationGrid? = nil) -> CGImage? {
        guard let bounds else { return nil }
        return MapImage.render(gridRows: rows, columns: columns, bounds: bounds, background: background) {
            switch sitesInView[$0] {
            case 0: MapColor(red: 0, green: 0, blue: 0, alpha: 0)
            case 1: MapColor(red: 0.1, green: 0.8, blue: 0.3, alpha: 0.45)
            default: MapColor(red: 0.1, green: 0.45, blue: 1, alpha: 0.5)
            }
        }
    }
}

extension SitePlan {
    /// A picture of the coverage and the numbered sites on shaded relief, for viewing without a map.
    public func picture(of grid: ElevationGrid) -> CGImage? {
        guard let bounds, let image = overlay(background: grid) else { return nil }
        return MapImage.mark(sites.map(\.coordinate), on: image, bounds: bounds)
    }
}

public enum ToolError: Error, Equatable, Sendable, LocalizedError {
    case invalidInput(String)
    /// A page that can't be read on this device.
    case unreadablePage(String)

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let reason): "Invalid input: \(reason)."
        case .unreadablePage(let reason): "Unreadable page: \(reason)"
        }
    }
}

extension MapImage {
    /// Draws one color for each cell of a coarse grid, optionally on top of shaded relief.
    static func render(
        gridRows rows: Int,
        columns: Int,
        bounds: GeoBounds,
        background: ElevationGrid?,
        color: (Int) -> MapColor
    ) -> CGImage? {
        let scale = max(1, 900 / max(rows, columns))
        return render(width: columns * scale, height: rows * scale, bounds: bounds) { south, east in
            let row = min(max(Int(south * Double(rows)), 0), rows - 1)
            let column = min(Int(east * Double(columns)), columns - 1)
            let value = color(row * columns + column)
            guard let background else { return value }
            return value.over(relief(of: background, in: bounds, atSouth: south, east: east))
        }
    }
}
