import Foundation

/// Determines what can be seen, or reached by radio, from a point on the terrain.
public struct LineOfSight: Hashable, Codable, Sendable {
    /// Height of the observer or antenna above the ground, in meters.
    public var observerHeight: Double
    /// Height above the ground of whatever should be visible, in meters.
    public var targetHeight: Double
    /// Nothing farther away than this counts as visible, in meters.
    public var range: Double
    /// How strongly the atmosphere bends the line of sight toward the ground, as a fraction of the Earth's
    /// curvature. About 0.13 for light and 0.25 for radio.
    public var refraction: Double

    public init(
        observerHeight: Double = 2,
        targetHeight: Double = 0,
        range: Double,
        refraction: Double = 0.13
    ) {
        self.observerHeight = observerHeight
        self.targetHeight = targetHeight
        self.range = range
        self.refraction = refraction
    }

    /// Finds out which of the targets are visible from a cell. The observer always sees its own cell.
    public func visibility(of targets: [GridCell], from observer: GridCell, in grid: ElevationGrid) -> Bitmap
    {
        var result = Bitmap(count: targets.count)
        // How far the ground curves away from a straight line at distance d is d² times this.
        let curvature = (1 - refraction) / (2 * Geodesy.earthRadius)
        grid.elevations.withUnsafeBufferPointer { elevations in
            let eye = Double(elevations[observer.row * grid.columns + observer.column]) + observerHeight
            for (index, target) in targets.enumerated() {
                let down = Double(target.row - observer.row)
                let across = Double(target.column - observer.column)
                let distance = hypot(down * grid.cellHeight, across * grid.cellWidth)
                guard distance <= range else { continue }
                let ground = Double(elevations[target.row * grid.columns + target.column])
                let rise = ground + targetHeight - eye - distance * distance * curvature
                if Self.isClear(
                    from: observer,
                    to: target,
                    eye: eye,
                    rise: rise,
                    distance: distance,
                    curvature: curvature,
                    elevations: elevations,
                    columns: grid.columns
                ) {
                    result.insert(index)
                }
            }
        }
        return result
    }

    /// Walks along the line one row or column at a time, whichever the line crosses more of, and compares the
    /// height of the line with the ground below it.
    @inline(__always)
    private static func isClear(
        from observer: GridCell,
        to target: GridCell,
        eye: Double,
        rise: Double,
        distance: Double,
        curvature: Double,
        elevations: UnsafeBufferPointer<Int16>,
        columns: Int
    ) -> Bool {
        let down = target.row - observer.row
        let across = target.column - observer.column
        let steps = max(abs(down), abs(across))
        guard steps > 1 else { return true }

        // The line passes between two neighboring samples at each step. They are `minorStride` apart.
        let isVertical = abs(down) >= abs(across)
        let majorStride = isVertical ? down.signum() * columns : across.signum()
        let minorStride = isVertical ? 1 : columns
        let slope = Double(isVertical ? across : down) / Double(steps)
        let origin = observer.row * columns + observer.column
        let bend = distance * distance * curvature

        for step in 1..<steps {
            let offset = slope * Double(step)
            let whole = offset.rounded(.down)
            let fraction = offset - whole
            let index = origin + step * majorStride + Int(whole) * minorStride
            var ground = Double(elevations[index])
            // With a fraction of zero, the second sample may be outside the grid.
            if fraction > 0 { ground += fraction * (Double(elevations[index + minorStride]) - ground) }
            let t = Double(step) / Double(steps)
            if ground - t * t * bend > eye + t * rise { return false }
        }
        return true
    }
}

/// A fixed number of bits, with fast set operations.
public struct Bitmap: Hashable, Sendable {
    public let count: Int
    private var words: [UInt64]

    public init(count: Int) {
        self.count = count
        words = Array(repeating: 0, count: (count + 63) / 64)
    }

    public var population: Int { words.reduce(0) { $0 + $1.nonzeroBitCount } }

    public func contains(_ index: Int) -> Bool { words[index >> 6] >> UInt64(index & 63) & 1 == 1 }

    public mutating func insert(_ index: Int) {
        precondition(index < count)
        words[index >> 6] |= 1 << UInt64(index & 63)
    }

    public mutating func formUnion(_ other: Bitmap) {
        precondition(count == other.count)
        for index in words.indices { words[index] |= other.words[index] }
    }

    /// How many bits are set here but not in the other bitmap.
    public func populationExcluding(_ other: Bitmap) -> Int {
        precondition(count == other.count)
        return zip(words, other.words).reduce(0) { $0 + ($1.0 & ~$1.1).nonzeroBitCount }
    }
}

extension Bitmap: Codable {
    private enum CodingKeys: CodingKey { case count, words }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(count, forKey: .count)
        try container.encode(words.littleEndianData, forKey: .words)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        count = try container.decode(Int.self, forKey: .count)
        words = try [UInt64](littleEndianData: container.decode(Data.self, forKey: .words))
        guard count >= 0, count <= words.count * 64, words.count == (count + 63) / 64 else {
            throw DecodingError.dataCorruptedError(
                forKey: .words,
                in: container,
                debugDescription: "Wrong size"
            )
        }
    }
}
