import Foundation

/// The contents of an HGT file: one square degree of elevations from the Shuttle Radar Topography Mission.
///
/// The file is a square of big-endian 16-bit integers, starting in the northwest. Tiles include the samples on
/// all four edges, so neighboring tiles overlap by one row or column.
struct ElevationTile {
    /// Marks samples the radar could not measure.
    static let void = Int16.min

    /// Steps between samples per degree: 1200 (about 90 m) or 3600 (about 30 m).
    let samplesPerDegree: Int
    private let data: Data

    init(data: Data) throws {
        switch data.count {
        case 1201 * 1201 * 2: samplesPerDegree = 1200
        case 3601 * 3601 * 2: samplesPerDegree = 3600
        default: throw TerrainError.invalidTile("unexpected size of \(data.count) bytes")
        }
        self.data = data
    }

    /// Copies samples from one row. `row` 0 is the northern edge.
    func copyRow(_ row: Int, columns: StrideTo<Int>, to output: inout [Int16], at start: Int) {
        let offset = row * (samplesPerDegree + 1)
        data.withUnsafeBytes { bytes in
            var target = start
            for column in columns {
                let sample = bytes.loadUnaligned(fromByteOffset: (offset + column) * 2, as: Int16.self)
                output[target] = Int16(bigEndian: sample)
                target += 1
            }
        }
    }

    subscript(row: Int, column: Int) -> Int16 {
        data.withUnsafeBytes { bytes in
            let index = row * (samplesPerDegree + 1) + column
            return Int16(bigEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
        }
    }
}

public enum TerrainError: Error, Equatable, Sendable, LocalizedError {
    /// There is no elevation data for these tiles on this device.
    case missingTiles([TileID])
    case invalidTile(String)
    case invalidArea
    case downloadFailed(TileID, status: Int)

    public var errorDescription: String? {
        switch self {
        case .missingTiles(let tiles):
            "No elevation data for \(tiles.map(\.description).joined(separator: ", ")). Download it first."
        case .invalidTile(let reason): "Not a valid elevation file: \(reason)."
        case .invalidArea: "The area is empty, too large, or too close to a pole."
        case .downloadFailed(let tile, let status): "Could not download \(tile) (HTTP status \(status))."
        }
    }
}
