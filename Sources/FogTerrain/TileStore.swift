import Foundation

/// Elevation tiles stored on this device.
///
/// Tiles are read from any number of read-only directories, such as an app's resources, and one writable
/// directory that receives downloads and imports.
public actor TileStore {
    /// A public copy of the SRTM data. See `docs/elevation-data.md` for its sources and terms.
    public static let defaultSource = URL(string: "https://elevation-tiles-prod.s3.amazonaws.com/skadi/")!

    private let directory: URL
    private let bundled: [URL]
    private let source: URL

    public init(directory: URL, bundled: [URL] = [], source: URL = TileStore.defaultSource) {
        self.directory = directory
        self.bundled = bundled
        self.source = source
    }

    // MARK: Managing tiles

    /// All tiles on this device.
    public var tiles: [TileID] { Set(([directory] + bundled).flatMap(Self.tiles(in:))).sorted() }

    /// The tiles that can be deleted, which excludes those that came with the app.
    public var deletableTiles: [TileID] { Self.tiles(in: directory).sorted() }

    private static func tiles(in directory: URL) -> [TileID] {
        files(in: directory).map(\.tile)
    }

    /// File names may have more after the tile name, such as `N39W106.SRTMGL1.hgt`.
    private static func files(in directory: URL) -> [(tile: TileID, url: URL)] {
        let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        return (files ?? []).filter { $0.pathExtension == "hgt" }.compactMap { url in
            TileID(name: url.lastPathComponent).map { ($0, url) }
        }
    }

    /// The tiles needed for an area.
    public nonisolated func tiles(for bounds: GeoBounds) -> [TileID] {
        var tiles: [TileID] = []
        for latitude in Int(bounds.south.rounded(.down))..<Int(bounds.north.rounded(.up)) {
            for longitude in Int(bounds.west.rounded(.down))..<Int(bounds.east.rounded(.up)) {
                let normalized = longitude >= 180 ? longitude - 360 : longitude
                if let tile = TileID(latitude: latitude, longitude: normalized) { tiles.append(tile) }
            }
        }
        return tiles
    }

    /// Downloads a tile, unless it is already on this device. The server learns which area was requested.
    public func download(_ tile: TileID) async throws {
        guard locate(tile) == nil else { return }
        let name = tile.description
        let url = source.appending(path: "\(name.prefix(3))/\(name).hgt.gz")
        let (data, response) = try await URLSession.shared.data(from: url)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw TerrainError.downloadFailed(tile, status: status)
        }
        try save(data, as: tile)
    }

    /// Copies an `.hgt` or `.hgt.gz` file. The file name must start with the tile name.
    @discardableResult
    public func importTile(from file: URL) throws -> TileID {
        guard let tile = TileID(name: file.lastPathComponent) else {
            throw TerrainError.invalidTile("the file name must start with a tile name such as N39W106")
        }
        try save(Data(contentsOf: file), as: tile)
        return tile
    }

    public func delete(_ tile: TileID) throws {
        for file in Self.files(in: directory) where file.tile == tile {
            try FileManager.default.removeItem(at: file.url)
        }
    }

    private func save(_ data: Data, as tile: TileID) throws {
        let contents = Gzip.isCompressed(data) ? try Gzip.decompress(data) : data
        _ = try ElevationTile(data: contents)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try contents.write(to: directory.appending(path: "\(tile).hgt"), options: .atomic)
    }

    private func locate(_ tile: TileID) -> URL? {
        for directory in [directory] + bundled {
            let exact = directory.appending(path: "\(tile).hgt")
            if FileManager.default.fileExists(atPath: exact.path) { return exact }
            if let match = Self.files(in: directory).first(where: { $0.tile == tile }) { return match.url }
        }
        return nil
    }

    // MARK: Reading elevations

    /// Reads the elevations of an area, joining tiles as needed.
    ///
    /// - Parameters:
    ///   - maximumCells: Large areas are read at a lower resolution to stay below this.
    ///   - flattensSea: Replaces elevations below sea level with zero. Downloaded tiles contain the depth of the
    ///     sea floor, but people look and send across the surface. Turn off for land below sea level, such as
    ///     Death Valley or the Dead Sea.
    /// - Throws: ``TerrainError/missingTiles(_:)`` if part of the area is not on this device.
    public func elevations(
        in bounds: GeoBounds,
        maximumCells: Int = 4_000_000,
        flattensSea: Bool = true
    ) throws -> ElevationGrid {
        var loaded: [TileID: ElevationTile] = [:]
        var missing: [TileID] = []
        for tile in tiles(for: bounds) {
            if let file = locate(tile) {
                loaded[tile] = try ElevationTile(data: Data(contentsOf: file, options: .mappedIfSafe))
            } else {
                missing.append(tile)
            }
        }
        guard missing.isEmpty else { throw TerrainError.missingTiles(missing) }
        guard let resolution = loaded.values.map(\.samplesPerDegree).min() else {
            throw TerrainError.invalidArea
        }

        // Samples are addressed by whole numbers of steps from the equator and the prime meridian, which avoids
        // rounding errors where tiles meet.
        let scale = Double(resolution)
        let area = (bounds.north - bounds.south) * (bounds.east - bounds.west) * scale * scale
        let stride = max(1, Int((area / Double(max(1, maximumCells))).squareRoot().rounded(.up)))
        let top = Int((bounds.north * scale).rounded(.down))
        let bottom = Int((bounds.south * scale).rounded(.up))
        let left = Int((bounds.west * scale).rounded(.up))
        let right = Int((bounds.east * scale).rounded(.down))
        guard top >= bottom, right >= left else { throw TerrainError.invalidArea }
        let rows = (top - bottom) / stride + 1
        let columns = (right - left) / stride + 1

        var elevations: [Int16] = []
        elevations.reserveCapacity(rows * columns)
        for row in 0..<rows {
            for column in 0..<columns {
                let y = top - row * stride
                let x = left + column * stride
                elevations.append(Self.sample(x: x, y: y, resolution: resolution, tiles: loaded))
            }
        }
        Self.fillVoids(&elevations, rows: rows, columns: columns)
        if flattensSea { for index in elevations.indices { elevations[index] = max(0, elevations[index]) } }
        return ElevationGrid(
            rows: rows,
            columns: columns,
            north: Double(top) / scale,
            west: Coordinate.normalized(Double(left) / scale),
            step: Double(stride) / scale,
            elevations: elevations
        )
    }

    private static func sample(x: Int, y: Int, resolution: Int, tiles: [TileID: ElevationTile]) -> Int16 {
        let (tileY, offsetY) = y.flooredDivision(by: resolution)
        let (tileX, offsetX) = x.flooredDivision(by: resolution)
        // Samples on an edge are in both tiles, and possibly only one of them is needed for the area.
        for (latitude, down) in [(tileY, resolution - offsetY)] + (offsetY == 0 ? [(tileY - 1, 0)] : []) {
            for (longitude, across) in [(tileX, offsetX)] + (offsetX == 0 ? [(tileX - 1, resolution)] : []) {
                let normalized =
                    longitude >= 180 ? longitude - 360 : longitude < -180 ? longitude + 360 : longitude
                guard let id = TileID(latitude: latitude, longitude: normalized), let tile = tiles[id] else {
                    continue
                }
                let factor = tile.samplesPerDegree / resolution
                return tile[down * factor, across * factor]
            }
        }
        return ElevationTile.void
    }

    /// Replaces unmeasured samples with the average of their neighbors, working inward from the edges of a gap.
    static func fillVoids(_ elevations: inout [Int16], rows: Int, columns: Int) {
        var voids = elevations.indices.filter { elevations[$0] == ElevationTile.void }
        while !voids.isEmpty {
            var filled: [(Int, Int16)] = []
            for index in voids {
                let row = index / columns
                let column = index % columns
                var sum = 0
                var count = 0
                for r in max(0, row - 1)...min(rows - 1, row + 1) {
                    for c in max(0, column - 1)...min(columns - 1, column + 1) {
                        let value = elevations[r * columns + c]
                        if value != ElevationTile.void {
                            sum += Int(value)
                            count += 1
                        }
                    }
                }
                if count > 0 { filled.append((index, Int16(sum / count))) }
            }
            guard !filled.isEmpty else {
                // Nothing was measured at all.
                for index in voids { elevations[index] = 0 }
                return
            }
            for (index, value) in filled { elevations[index] = value }
            voids.removeAll { elevations[$0] != ElevationTile.void }
        }
    }
}

extension Int {
    /// Division that rounds toward negative infinity, so that the remainder is never negative.
    func flooredDivision(by divisor: Int) -> (quotient: Int, remainder: Int) {
        let (quotient, remainder) = quotientAndRemainder(dividingBy: divisor)
        return remainder < 0 ? (quotient - 1, remainder + divisor) : (quotient, remainder)
    }
}

enum Gzip {
    static func isCompressed(_ data: Data) -> Bool { data.starts(with: [0x1f, 0x8b]) }

    /// Removes the gzip header, which Foundation can't read, and decompresses the rest.
    static func decompress(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        let error = TerrainError.invalidTile("damaged gzip file")
        guard bytes.count > 18, bytes[2] == 8 else { throw error }
        let flags = bytes[3]
        var start = 10
        if flags & 4 != 0 { start += 2 + Int(bytes[10]) + Int(bytes[11]) << 8 }
        for flag in [UInt8(8), 16] where flags & flag != 0 {
            // The original file name and a comment, both ending with a zero byte.
            guard start < bytes.count, let end = bytes[start...].firstIndex(of: 0) else { throw error }
            start = end + 1
        }
        if flags & 2 != 0 { start += 2 }
        guard start < bytes.count - 8 else { throw error }
        do {
            return try (Data(bytes[start..<bytes.count - 8]) as NSData).decompressed(using: .zlib) as Data
        } catch _ {
            throw error
        }
    }
}
