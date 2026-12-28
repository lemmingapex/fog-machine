import Foundation

/// A cell of an ``ElevationGrid``. Row 0 is the northernmost row and column 0 the westernmost column.
public struct GridCell: Hashable, Codable, Sendable {
    public var row: Int
    public var column: Int

    public init(row: Int, column: Int) {
        self.row = row
        self.column = column
    }
}

/// Elevations in meters, sampled at regular steps of latitude and longitude.
public struct ElevationGrid: Hashable, Sendable {
    public let rows: Int
    public let columns: Int
    /// Latitude of row 0.
    public let north: Double
    /// Longitude of column 0.
    public let west: Double
    /// Degrees between neighboring samples, in both directions.
    public let step: Double
    /// Row by row, starting in the northwest.
    public let elevations: [Int16]

    /// The size of a cell in meters. Constant across the grid, which is a good approximation for areas up to a
    /// couple of degrees in size.
    public let cellWidth: Double
    public let cellHeight: Double

    public init(rows: Int, columns: Int, north: Double, west: Double, step: Double, elevations: [Int16]) {
        precondition(rows > 0 && columns > 0 && step > 0 && elevations.count == rows * columns)
        self.rows = rows
        self.columns = columns
        self.north = north
        self.west = west
        self.step = step
        self.elevations = elevations
        let scale = Geodesy.metersPerDegree(atLatitude: north - Double(rows - 1) * step / 2)
        cellWidth = scale.longitude * step
        cellHeight = scale.latitude * step
    }

    public subscript(row: Int, column: Int) -> Int16 { elevations[row * columns + column] }

    public subscript(cell: GridCell) -> Int16 { self[cell.row, cell.column] }

    public func contains(_ cell: GridCell) -> Bool {
        (0..<rows).contains(cell.row) && (0..<columns).contains(cell.column)
    }

    public func coordinate(of cell: GridCell) -> Coordinate {
        Coordinate(
            latitude: north - Double(cell.row) * step,
            longitude: west + Double(cell.column) * step
        )
    }

    /// The cell whose sample is closest to a coordinate, or `nil` outside the grid.
    public func cell(at coordinate: Coordinate) -> GridCell? {
        var degreesEast = coordinate.longitude - west
        // Allow half a cell to the west before going around the world.
        if degreesEast < -step / 2 { degreesEast += 360 }
        let row = ((north - coordinate.latitude) / step).rounded()
        let column = (degreesEast / step).rounded()
        guard row >= 0, row < Double(rows), column >= 0, column < Double(columns) else { return nil }
        return GridCell(row: Int(row), column: Int(column))
    }

    /// The area covered by the cells, which extends half a cell beyond the outermost samples.
    public var bounds: GeoBounds? { bounds(rows: rows, columns: columns, blockSize: 1) }

    /// The area covered by square blocks of cells, counted from the northwest corner.
    ///
    /// Blocks along the south and east edges may extend beyond the grid. Anything drawn block by block must cover
    /// that whole area, or it won't line up with the map.
    public func bounds(rows: Int, columns: Int, blockSize: Int) -> GeoBounds? {
        let top = north + step / 2
        let left = west - step / 2
        return GeoBounds(
            south: top - Double(rows * blockSize) * step,
            west: left,
            north: top,
            east: left + Double(columns * blockSize) * step
        )
    }
}

extension ElevationGrid: Codable {
    private enum CodingKeys: CodingKey { case rows, columns, north, west, step, elevations }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rows, forKey: .rows)
        try container.encode(columns, forKey: .columns)
        try container.encode(north, forKey: .north)
        try container.encode(west, forKey: .west)
        try container.encode(step, forKey: .step)
        try container.encode(elevations.littleEndianData, forKey: .elevations)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try container.decode(Int.self, forKey: .rows)
        let columns = try container.decode(Int.self, forKey: .columns)
        let step = try container.decode(Double.self, forKey: .step)
        let elevations = try [Int16](
            littleEndianData: container.decode(Data.self, forKey: .elevations)
        )
        // This may come from another device, so check it instead of crashing later.
        let (count, overflow) = rows.multipliedReportingOverflow(by: columns)
        guard rows > 0, columns > 0, step > 0, !overflow, elevations.count == count else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: container.codingPath,
                    debugDescription: "Grid size doesn't match its contents"
                )
            )
        }
        self.init(
            rows: rows,
            columns: columns,
            north: try container.decode(Double.self, forKey: .north),
            west: try container.decode(Double.self, forKey: .west),
            step: step,
            elevations: elevations
        )
    }
}

extension Array where Element: FixedWidthInteger {
    /// Compact representation for sending over the network.
    public var littleEndianData: Data {
        #if _endian(little)
            withUnsafeBytes { Data($0) }
        #else
            map(\.littleEndian).withUnsafeBytes { Data($0) }
        #endif
    }

    public init(littleEndianData data: Data) {
        guard data.count >= MemoryLayout<Element>.size else {
            self = []
            return
        }
        let size = MemoryLayout<Element>.size
        self.init(unsafeUninitializedCapacity: data.count / size) { buffer, count in
            count = data.count / size
            data.copyBytes(to: UnsafeMutableRawBufferPointer(buffer), count: count * size)
        }
        #if !_endian(little)
            for index in indices { self[index] = Element(littleEndian: self[index]) }
        #endif
    }
}
