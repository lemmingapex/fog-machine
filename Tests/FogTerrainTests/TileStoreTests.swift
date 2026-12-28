import Foundation
import Testing

@testable import FogTerrain

struct TileIDTests {
    @Test func readsNames() {
        #expect(TileID(name: "N39W106.hgt") == TileID(latitude: 39, longitude: -106))
        #expect(TileID(name: "s01e006.hgt.gz") == TileID(latitude: -1, longitude: 6))
        // iOS adds a number when a file is imported twice. The old app then looked for the wrong file.
        #expect(TileID(name: "N38W075-1.hgt") == TileID(latitude: 38, longitude: -75))
    }

    @Test(arguments: ["", "N39", "X39W106", "N39W1066.hgt", "N95W106", "N39W181", "notes.txt"])
    func rejectsOtherNames(_ name: String) { #expect(TileID(name: name) == nil) }

    @Test func namesTheSouthwestCorner() {
        #expect(TileID(containing: Coordinate(latitude: 39.5, longitude: -105.5))?.description == "N39W106")
        #expect(TileID(containing: Coordinate(latitude: -0.5, longitude: 0.5))?.description == "S01E000")
        #expect(TileID(containing: Coordinate(latitude: 39, longitude: -105))?.description == "N39W105")
    }
}

final class TileStoreTests {
    private let directory = FileManager.default.temporaryDirectory.appending(
        path: "tiles-\(UUID().uuidString)"
    )

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// Writes a tile whose elevations depend on their position on Earth, so that any misplaced sample shows up.
    private func write(_ name: String, samplesPerDegree: Int = 1200, change: ((Int, Int) -> Int16?)? = nil)
        throws
    {
        let id = try #require(TileID(name: name))
        let side = samplesPerDegree + 1
        let factor = samplesPerDegree / 1200
        var samples = [Int16](repeating: 0, count: side * side)
        for row in 0..<side {
            for column in 0..<side {
                let y = (id.latitude + 1) * samplesPerDegree - row
                let x = id.longitude * samplesPerDegree + column
                let value = change?(row, column) ?? Self.expected(x: x, y: y, factor: factor)
                samples[row * side + column] = value.bigEndian
            }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try samples.withUnsafeBytes { Data($0) }.write(to: directory.appending(path: "\(name).hgt"))
    }

    /// Repeats only every 210,000 meridian steps, so it is continuous across tiles and unique nearby.
    private static func expected(x: Int, y: Int, factor: Int) -> Int16 {
        let wrapped = (x / factor + 216_000 * 2) % (360 * 1200)
        return Int16((wrapped * 7 + (y / factor) * 131 + 10_000_000) % 8000)
    }

    private func check(_ grid: ElevationGrid) {
        for cell in grid.allCells {
            let longitude = grid.west + Double(cell.column) * grid.step
            let x = Int((longitude * 1200).rounded())
            let y = Int(((grid.north - Double(cell.row) * grid.step) * 1200).rounded())
            if grid[cell] != Self.expected(x: x, y: y, factor: 1) {
                Issue.record("Wrong elevation at \(cell)")
                return
            }
        }
    }

    @Test func joinsFourTiles() async throws {
        for name in ["N39W106", "N39W105", "N40W106", "N40W105"] { try write(name) }
        let store = TileStore(directory: directory)
        let bounds = try #require(GeoBounds(south: 39.98, west: -105.01, north: 40.01, east: -104.985))
        let grid = try await store.elevations(in: bounds)
        #expect(grid.rows == 37 && grid.columns == 31)
        check(grid)
    }

    @Test func joinsTilesAcrossThe180thMeridian() async throws {
        for name in ["S18E179", "S18W180"] { try write(name) }
        let store = TileStore(directory: directory)
        let bounds = try #require(GeoBounds(south: -17.5, west: 179.99, north: -17.49, east: -179.99))
        let grid = try await store.elevations(in: bounds)
        #expect(grid.columns == 25)
        check(grid)
    }

    @Test func needsOnlyOneTileUpToItsEdges() async throws {
        try write("N39W106")
        let store = TileStore(directory: directory)
        let bounds = try #require(GeoBounds(south: 39, west: -106, north: 40, east: -105))
        let grid = try await store.elevations(in: bounds)
        #expect(grid.rows == 1201 && grid.columns == 1201)
        check(grid)
    }

    @Test func mixesResolutions() async throws {
        try write("N39W106", samplesPerDegree: 3600)
        try write("N39W105")
        let store = TileStore(directory: directory)
        let bounds = try #require(GeoBounds(south: 39.5, west: -105.01, north: 39.51, east: -104.99))
        let grid = try await store.elevations(in: bounds)
        #expect(abs(grid.step - 1.0 / 1200) < 1e-12)
        check(grid)
    }

    @Test func limitsTheNumberOfCells() async throws {
        try write("N39W106")
        let store = TileStore(directory: directory)
        let bounds = try #require(GeoBounds(south: 39.1, west: -105.9, north: 39.9, east: -105.1))
        let grid = try await store.elevations(in: bounds, maximumCells: 10_000)
        #expect(grid.rows * grid.columns <= 10_000)
        #expect(grid.rows * grid.columns > 5_000)
        check(grid)
    }

    @Test func fillsVoids() async throws {
        try write("N39W106") { row, column in
            (100..<110).contains(row) && (100..<110).contains(column) ? .min : 500
        }
        let store = TileStore(directory: directory)
        let bounds = try #require(GeoBounds(south: 39.85, west: -105.95, north: 39.95, east: -105.85))
        let grid = try await store.elevations(in: bounds)
        #expect(grid.elevations.allSatisfy { $0 == 500 })
    }

    @Test func treatsTheSeaFloorAsWater() async throws {
        try write("N39W105") { row, _ in row < 600 ? -2000 : 50 }
        let store = TileStore(directory: directory)
        let bounds = try #require(GeoBounds(south: 39.4, west: -104.6, north: 39.6, east: -104.4))
        let flattened = try await store.elevations(in: bounds)
        #expect(Set(flattened.elevations) == [0, 50])
        let unchanged = try await store.elevations(in: bounds, flattensSea: false)
        #expect(Set(unchanged.elevations) == [-2000, 50])
    }

    @Test func acceptsLongerFileNames() async throws {
        try write("N39W105")
        try FileManager.default.moveItem(
            at: directory.appending(path: "N39W105.hgt"),
            to: directory.appending(path: "N39W105.SRTMGL1.hgt")
        )
        let store = TileStore(directory: directory)
        #expect(await store.tiles.map(\.description) == ["N39W105"])
        let bounds = try #require(GeoBounds(south: 39.4, west: -104.6, north: 39.5, east: -104.5))
        check(try await store.elevations(in: bounds))
        try await store.delete(try #require(TileID(name: "N39W105")))
        #expect(await store.tiles.isEmpty)
    }

    @Test func reportsMissingTiles() async throws {
        try write("N39W106")
        let store = TileStore(directory: directory)
        let bounds = try #require(GeoBounds(south: 39.5, west: -105.1, north: 40.1, east: -105.05))
        await #expect(throws: TerrainError.missingTiles([try #require(TileID(name: "N40W106"))])) {
            try await store.elevations(in: bounds)
        }
    }

    @Test func importsListsAndDeletes() async throws {
        try write("N39W106")
        let store = TileStore(directory: directory.appending(path: "imported"), bundled: [directory])
        let copy = directory.appending(path: "N39W105-2.hgt")
        try FileManager.default.copyItem(at: directory.appending(path: "N39W106.hgt"), to: copy)
        let imported = try await store.importTile(from: copy)
        #expect(imported.description == "N39W105")
        #expect(await store.deletableTiles == [imported])
        #expect(await store.tiles.map(\.description) == ["N39W106", "N39W105"])
        try await store.delete(imported)
        #expect(await store.deletableTiles.isEmpty)
    }

    @Test func refusesFilesThatAreNotTiles() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = TileStore(directory: directory.appending(path: "imported"))
        for contents in [
            Data(), Data("hello".utf8), Data([0x1f, 0x8b, 8, 0]),
            Data([0x1f, 0x8b] + Array(repeating: 8, count: 50)),
        ] {
            let file = directory.appending(path: "N10E010.hgt")
            try contents.write(to: file)
            await #expect(throws: TerrainError.self) { try await store.importTile(from: file) }
        }
        #expect(await store.tiles.isEmpty)
    }

    @Test func decompressesGzip() throws {
        // The header may or may not contain the original file name.
        let text = "fog machine"
        let deflated = try (Data(text.utf8) as NSData).compressed(using: .zlib) as Data
        let trailer = Data(count: 8)
        let plain = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3]) + deflated + trailer
        let named = Data([0x1f, 0x8b, 8, 8, 0, 0, 0, 0, 0, 3]) + Data("a.txt\0".utf8) + deflated + trailer
        #expect(try Gzip.decompress(plain) == Data(text.utf8))
        #expect(try Gzip.decompress(named) == Data(text.utf8))
    }
}
