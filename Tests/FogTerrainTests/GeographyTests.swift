import Foundation
import Testing

@testable import FogTerrain

struct GeographyTests {
    @Test func measuresDistances() {
        // Denver to Boulder is about 39 km.
        let denver = Coordinate(latitude: 39.7392, longitude: -104.9903)
        let boulder = Coordinate(latitude: 40.0150, longitude: -105.2705)
        #expect(abs(Geodesy.distance(from: denver, to: boulder) - 38_900) < 400)
        // Across the 180th meridian, one degree at the equator.
        let distance = Geodesy.distance(
            from: Coordinate(latitude: 0, longitude: 179.5),
            to: Coordinate(latitude: 0, longitude: -179.5)
        )
        #expect(abs(distance - 111_195) < 10)
    }

    @Test func knowsTheLengthOfADegree() {
        #expect(abs(Geodesy.metersPerDegree(atLatitude: 0).longitude - 111_319.5) < 1)
        #expect(abs(Geodesy.metersPerDegree(atLatitude: 0).latitude - 110_574.3) < 1)
        #expect(abs(Geodesy.metersPerDegree(atLatitude: 60).longitude - 55_800) < 10)
    }

    @Test(arguments: [(190.0, -170.0), (-190, 170), (180, -180), (-180, -180), (0, 0), (540, -180)])
    func normalizesLongitude(_ input: Double, _ expected: Double) {
        #expect(Coordinate(latitude: 0, longitude: input).longitude == expected)
    }

    @Test func boundsMayCrossThe180thMeridian() throws {
        let bounds = try #require(GeoBounds(south: -18, west: 179, north: -17, east: -179))
        #expect(bounds.east == 181)
        #expect(bounds.center == Coordinate(latitude: -17.5, longitude: -180))
        let around = try #require(GeoBounds(center: Coordinate(latitude: 0, longitude: 179.99), radius: 5000))
        #expect(around.west < 180 && around.east > 180)
    }

    @Test func rejectsImpossibleBounds() {
        #expect(GeoBounds(south: 1, west: 0, north: 0, east: 1) == nil)
        #expect(GeoBounds(south: 0, west: 0, north: 1, east: 0) == nil)
        #expect(GeoBounds(south: 89, west: 0, north: 90, east: 1) == nil)
        #expect(GeoBounds(south: .nan, west: 0, north: 1, east: 1) == nil)
        #expect(GeoBounds(center: Coordinate(latitude: 90, longitude: 0), radius: 1000) == nil)
    }
}

struct ElevationGridTests {
    @Test func convertsBetweenCellsAndCoordinates() {
        let grid = makeGrid(rows: 7, columns: 13)
        for cell in grid.allCells { #expect(grid.cell(at: grid.coordinate(of: cell)) == cell) }
        #expect(grid.cell(at: Coordinate(latitude: 40.01, longitude: -105.499)) == nil)
        #expect(grid.cell(at: Coordinate(latitude: 40, longitude: -105.6)) == nil)
    }

    @Test func worksAcrossThe180thMeridian() {
        let grid = makeGrid(rows: 3, columns: 9, north: 0, west: 179.5, step: 0.125)
        for cell in grid.allCells { #expect(grid.cell(at: grid.coordinate(of: cell)) == cell) }
        #expect(grid.coordinate(of: GridCell(row: 0, column: 8)).longitude == -179.5)
    }

    @Test func survivesEncoding() throws {
        let grid = makeGrid(rows: 5, columns: 4) { row, column in row * 1000 - column * 700 }
        let data = try PropertyListEncoder().encode(grid)
        #expect(try PropertyListDecoder().decode(ElevationGrid.self, from: data) == grid)
    }

    @Test func rejectsInconsistentData() throws {
        let json = #"{"rows":2,"columns":9,"north":0,"west":0,"step":1,"elevations":"AAAA"}"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ElevationGrid.self, from: Data(json.utf8))
        }
        let huge = #"{"rows":4611686018427387904,"columns":4,"north":0,"west":0,"step":1,"elevations":""}"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ElevationGrid.self, from: Data(huge.utf8))
        }
    }
}

struct MapImageTests {
    @Test func compensatesForTheMercatorProjection() throws {
        let bounds = try #require(GeoBounds(south: 0, west: 0, north: 60, east: 10))
        #expect(abs(MapImage.latitudeFraction(atImageFraction: 0, bounds: bounds)) < 1e-9)
        #expect(abs(MapImage.latitudeFraction(atImageFraction: 1, bounds: bounds) - 1) < 1e-9)
        // Halfway down a Mercator map from 60° N to the equator is 35.26° N, not 30° N.
        let middle = MapImage.latitudeFraction(atImageFraction: 0.5, bounds: bounds)
        #expect(abs(60 - middle * 60 - 35.264) < 0.01)
    }

    @Test func findsPositions() throws {
        // Crosses the 180th meridian.
        let bounds = try #require(GeoBounds(south: 0, west: 175, north: 60, east: 185))
        let position = MapImage.position(of: Coordinate(latitude: 35.2644, longitude: -177.5), in: bounds)
        #expect(abs(position.x - 0.75) < 1e-9)
        #expect(abs(position.y - 0.5) < 1e-4)
    }

    @Test func marksTheRightPlace() throws {
        let bounds = try #require(GeoBounds(south: 0, west: 0, north: 1, east: 1))
        let gray = try #require(
            MapImage.render(width: 200, height: 200, bounds: bounds) { _, _ in
                MapColor(red: 0.5, green: 0.5, blue: 0.5)
            }
        )
        let northeast = Coordinate(latitude: 0.9, longitude: 0.8)
        let image = try #require(MapImage.mark([northeast], on: gray, bounds: bounds))
        let bytes = [UInt8](try #require(image.dataProvider?.data) as Data)
        let changed = (0..<200 * 200).filter {
            abs(Int(bytes[$0 / 200 * image.bytesPerRow + $0 % 200 * 4]) - 128) > 8
        }
        #expect(!changed.isEmpty)
        #expect(changed.allSatisfy { abs($0 % 200 - 160) <= 5 && abs($0 / 200 - 20) <= 5 })
    }

    @Test func putsNorthAtTheTop() throws {
        let bounds = try #require(GeoBounds(south: 0, west: 0, north: 1, east: 1))
        let image = try #require(
            MapImage.render(width: 2, height: 2, bounds: bounds) { south, east in
                MapColor(red: south < 0.5 ? 1 : 0, green: east < 0.5 ? 1 : 0, blue: 0)
            }
        )
        let bytes = [UInt8](try #require(image.dataProvider?.data) as Data)
        #expect(bytes == [255, 255, 0, 255, 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 0, 255])
        #expect(MapImage.png(image)?.starts(with: [0x89, 0x50, 0x4e, 0x47]) == true)
    }
}
