import Foundation

/// Simulates people walking across terrain without a known destination.
///
/// Walkers mostly keep going in the same direction, prefer easy ground, slow down on slopes according to
/// [Tobler's hiking function](https://en.wikipedia.org/wiki/Tobler%27s_hiking_function), and may stop for good.
/// The model knows nothing about paths, rivers, vegetation, weather or how lost people behave.
public struct WalkModel: Hashable, Codable, Sendable {
    /// Hours since the person was last seen.
    public var hours: Double
    /// Walking speed relative to a healthy adult on a footpath. Off-path walking is about 0.6.
    public var pace: Double
    /// About how far walkers go, in meters, before they no longer remember their original direction.
    public var persistence: Double
    /// The chance per hour that a walker stops and stays put.
    public var stoppingRate: Double
    /// The steepest ground that can be walked, as rise over run. Steeper ground can't be crossed in any direction.
    public var maximumSlope: Double

    public init(
        hours: Double,
        pace: Double = 0.6,
        persistence: Double = 250,
        stoppingRate: Double = 0.1,
        maximumSlope: Double = 1
    ) {
        self.hours = hours
        self.pace = pace
        self.persistence = persistence
        self.stoppingRate = stoppingRate
        self.maximumSlope = maximumSlope
    }

    /// Walking speed in meters per second on a slope, before applying ``pace``.
    static func speed(onSlope slope: Double) -> Double {
        6 / 3.6 * exp(-3.5 * abs(slope + 0.05))
    }

    /// The directions considered at each step, relative to the current one.
    private static let headings = (0..<8).map { Double($0) * .pi / 4 }

    /// How much to favor each direction, so that on level ground the change in direction has the given mean
    /// cosine. Steps are as long as grid cells, so this keeps the result independent of the grid's resolution.
    static func preferences(forMeanCosine target: Double) -> [Double] {
        func weights(_ strength: Double) -> [Double] { headings.map { exp(strength * (cos($0) - 1)) } }
        func meanCosine(_ strength: Double) -> Double {
            let weights = weights(strength)
            // All directions are also turned by up to an eighth of pi either way.
            let halfWidth = Double.pi / 8
            let turning = sin(halfWidth) / halfWidth
            return turning * zip(weights, headings).reduce(0) { $0 + $1.0 * cos($1.1) } / weights.reduce(0, +)
        }
        var range = (low: 0.0, high: 100.0)
        for _ in 0..<50 {
            let middle = (range.low + range.high) / 2
            if meanCosine(middle) < target { range.low = middle } else { range.high = middle }
        }
        return weights(range.low)
    }

    /// The farthest anyone can get, in meters. Reached by going slightly downhill all the way.
    public var maximumDistance: Double { Self.speed(onSlope: -0.05) * pace * hours * 3600 }

    /// How large an area to simulate, in meters from the start, so that hardly anyone leaves it.
    public var suggestedRadius: Double {
        let distanceWalked = maximumDistance
        // Changing direction at random makes the typical distance from the start grow with the square root.
        let typical = (2 * persistence * distanceWalked).squareRoot()
        return min(max(4 * typical, 1000), distanceWalked + 500)
    }

    /// Simulates some of the walkers and counts where they end up.
    ///
    /// Each walker has its own random numbers, derived from the seed and its index. The combined result is
    /// therefore the same however the walkers are divided among devices.
    public func simulate(
        walkers: Range<Int>,
        from start: GridCell,
        in grid: ElevationGrid,
        seed: UInt64,
        into heatMap: inout HeatMap
    ) {
        // Steps as long as a cell can't jump over a ridge or a ditch.
        let stride = min(grid.cellWidth, grid.cellHeight)
        guard stride > 0, stride.isFinite else { return }
        let headings = Self.headings
        let preferences = Self.preferences(forMeanCosine: exp(-stride / max(persistence, 1e-9)))
        let width = Double(grid.columns - 1) * grid.cellWidth
        let height = Double(grid.rows - 1) * grid.cellHeight
        let time = hours * 3600

        grid.elevations.withUnsafeBufferPointer { elevations in
            /// Walking speed in a direction, given as a vector of length one, or zero if the ground is too steep.
            /// Distances are measured from the northwest corner. Outside the grid there is no elevation, so assume
            /// level ground.
            func speed(atX x: Double, y: Double, towardX dx: Double, y dy: Double) -> Double {
                guard x >= 0, y >= 0, x < width, y < height else { return Self.speed(onSlope: 0) }
                let across = x / grid.cellWidth
                let down = y / grid.cellHeight
                let column = min(Int(across), grid.columns - 2)
                let row = min(Int(down), grid.rows - 2)
                let index = row * grid.columns + column
                let northwest = Double(elevations[index])
                let northeast = Double(elevations[index + 1])
                let southwest = Double(elevations[index + grid.columns])
                let southeast = Double(elevations[index + grid.columns + 1])
                // Interpolate between the four samples around this position.
                let (u, v) = (across - Double(column), down - Double(row))
                let east = ((northeast - northwest) * (1 - v) + (southeast - southwest) * v) / grid.cellWidth
                let south =
                    ((southwest - northwest) * (1 - u) + (southeast - northeast) * u) / grid.cellHeight
                guard east * east + south * south <= maximumSlope * maximumSlope else { return 0 }
                return Self.speed(onSlope: east * dx + south * dy)
            }

            var weights = [Double](repeating: 0, count: 8)
            var speeds = [Double](repeating: 0, count: 8)
            for walker in walkers {
                var random = SplitMix64(seed: seed, stream: UInt64(walker))
                var x = Double(start.column) * grid.cellWidth
                var y = Double(start.row) * grid.cellHeight
                var heading = random.unit() * 2 * .pi
                var remaining = time
                if stoppingRate > 0 {
                    remaining = min(remaining, -log(1 - random.unit()) / stoppingRate * 3600)
                }
                var isOutside = false

                while remaining > 0 {
                    // Try eight directions relative to the current one, turned a little to avoid a fixed pattern.
                    let turn = heading + (random.unit() - 0.5) * .pi / 4
                    var total = 0.0
                    for index in 0..<8 {
                        let direction = turn + headings[index]
                        let (dx, dy) = (cos(direction), -sin(direction))
                        speeds[index] = speed(
                            atX: x + stride / 2 * dx,
                            y: y + stride / 2 * dy,
                            towardX: dx,
                            y: dy
                        )
                        weights[index] = speeds[index] * preferences[index]
                        total += weights[index]
                    }
                    guard total > 0 else { break }
                    var pick = random.unit() * total
                    var choice = 7
                    for index in 0..<8 {
                        pick -= weights[index]
                        if pick < 0 {
                            choice = index
                            break
                        }
                    }
                    guard speeds[choice] > 0 else { continue }

                    heading = turn + headings[choice]
                    let duration = stride / (speeds[choice] * pace)
                    let distance = stride * min(1, remaining / duration)
                    remaining -= duration
                    x += distance * cos(heading)
                    y -= distance * sin(heading)
                    guard x >= 0, y >= 0, x <= width, y <= height else {
                        isOutside = true
                        break
                    }
                }

                if isOutside {
                    heatMap.countOutside()
                } else {
                    heatMap.count(
                        row: Int((y / grid.cellHeight).rounded()),
                        column: Int((x / grid.cellWidth).rounded())
                    )
                }
            }
        }
    }
}

/// A small, fast random number generator that gives the same numbers on every device.
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64, stream: UInt64) {
        state = seed
        // Mix the seed first, so that nearby seeds and streams are unrelated.
        state = next() ^ (stream &* 0xd1b5_4a32_d192_ed03)
        state = next()
    }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    /// A number from 0 up to but not including 1.
    mutating func unit() -> Double { Double(next() >> 11) * 0x1p-53 }
}

/// Counts of events across an area, collected in square bins of grid cells.
public struct HeatMap: Hashable, Sendable {
    public let rows: Int
    public let columns: Int
    /// The size of a bin in grid cells.
    public let binSize: Int
    public private(set) var counts: [UInt32]
    /// Events beyond the edge of the grid.
    public private(set) var outside: UInt32 = 0

    /// - Parameter maximumBins: The largest number of bins along either side.
    public init(for grid: ElevationGrid, maximumBins: Int = 160) {
        binSize = max(1, (max(grid.rows, grid.columns) + maximumBins - 1) / maximumBins)
        rows = (grid.rows + binSize - 1) / binSize
        columns = (grid.columns + binSize - 1) / binSize
        counts = Array(repeating: 0, count: rows * columns)
    }

    public var total: Int { counts.reduce(Int(outside)) { $0 + Int($1) } }

    public subscript(row: Int, column: Int) -> UInt32 { counts[row * columns + column] }

    /// - Parameters: The grid cell, not the bin.
    mutating func count(row: Int, column: Int) { counts[row / binSize * columns + column / binSize] += 1 }

    mutating func countOutside() { outside += 1 }

    /// Returns `false` and changes nothing if the maps have different shapes.
    public mutating func add(_ other: HeatMap) -> Bool {
        guard rows == other.rows, columns == other.columns, binSize == other.binSize else { return false }
        for index in counts.indices { counts[index] &+= other.counts[index] }
        outside &+= other.outside
        return true
    }

    /// The smallest set of bins that together contain the given share of all events, as a yes or no for each bin.
    public func densestBins(containing share: Double) -> [Bool] {
        var result = [Bool](repeating: false, count: counts.count)
        var needed = share * Double(total)
        for index in counts.indices.sorted(by: { (counts[$0], $1) > (counts[$1], $0) }) {
            guard needed > 0, counts[index] > 0 else { break }
            result[index] = true
            needed -= Double(counts[index])
        }
        return result
    }
}

extension HeatMap: Codable {
    private enum CodingKeys: CodingKey { case rows, columns, binSize, counts, outside }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rows, forKey: .rows)
        try container.encode(columns, forKey: .columns)
        try container.encode(binSize, forKey: .binSize)
        try container.encode(outside, forKey: .outside)
        try container.encode(counts.littleEndianData, forKey: .counts)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rows = try container.decode(Int.self, forKey: .rows)
        columns = try container.decode(Int.self, forKey: .columns)
        binSize = try container.decode(Int.self, forKey: .binSize)
        outside = try container.decode(UInt32.self, forKey: .outside)
        counts = try [UInt32](littleEndianData: container.decode(Data.self, forKey: .counts))
        let (size, overflow) = rows.multipliedReportingOverflow(by: columns)
        guard rows > 0, columns > 0, binSize > 0, !overflow, counts.count == size else {
            throw DecodingError.dataCorruptedError(
                forKey: .counts,
                in: container,
                debugDescription: "Wrong size"
            )
        }
    }
}
