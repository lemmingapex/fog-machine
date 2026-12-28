import Foundation
import Testing

@testable import FogTerrain

struct WalkModelTests {
    private func simulate(
        _ model: WalkModel,
        _ grid: ElevationGrid,
        from start: GridCell,
        walkers: Range<Int> = 0..<2000,
        seed: UInt64 = 1
    ) -> HeatMap {
        var map = HeatMap(for: grid, maximumBins: 1000)
        model.simulate(walkers: walkers, from: start, in: grid, seed: seed, into: &map)
        return map
    }

    private func distances(_ map: HeatMap, _ grid: ElevationGrid, from start: GridCell) -> [Double] {
        grid.allCells.flatMap { cell -> [Double] in
            let distance = hypot(
                Double(cell.row - start.row) * grid.cellHeight,
                Double(cell.column - start.column) * grid.cellWidth
            )
            return Array(repeating: distance, count: Int(map[cell.row, cell.column]))
        }
    }

    @Test func followsToblersHikingFunction() {
        #expect(abs(WalkModel.speed(onSlope: -0.05) * 3.6 - 6) < 1e-9)
        #expect(abs(WalkModel.speed(onSlope: 0) * 3.6 - 5.037) < 0.001)
        #expect(WalkModel.speed(onSlope: 0.3) < WalkModel.speed(onSlope: -0.3))
    }

    @Test func determinedWalkersCoverTheExpectedDistance() throws {
        let grid = makeGrid(rows: 201, columns: 201)
        let start = GridCell(row: 100, column: 100)
        // Very persistent, so nearly straight. The small turns shorten the distance by a few percent.
        let model = WalkModel(hours: 1, pace: 1, persistence: 1e6, stoppingRate: 0)
        let reached = distances(simulate(model, grid, from: start), grid, from: start)
        let mean = reached.reduce(0, +) / Double(reached.count)
        #expect((3000...5037).contains(mean))
        #expect(try #require(reached.max()) <= 5037 + 100)
        #expect(model.maximumDistance > 5037)
    }

    @Test func spreadsEvenlyOnFlatGround() {
        let grid = makeGrid(rows: 201, columns: 201)
        let start = GridCell(row: 100, column: 100)
        let map = simulate(WalkModel(hours: 1), grid, from: start, walkers: 0..<20_000)
        var quadrants = [0, 0, 0, 0]
        for cell in grid.allCells where cell.row != 100 && cell.column != 100 {
            quadrants[(cell.row > 100 ? 2 : 0) + (cell.column > 100 ? 1 : 0)] += Int(
                map[cell.row, cell.column]
            )
        }
        let mean = Double(quadrants.reduce(0, +)) / 4
        #expect(mean > 4000)
        for count in quadrants { #expect(abs(Double(count) / mean - 1) < 0.05, "\(quadrants)") }
    }

    @Test func doesNotDependOnTheResolution() {
        let coarse = makeGrid(rows: 201, columns: 201)
        let fine = makeGrid(rows: 601, columns: 601, step: 1 / 3600)
        let model = WalkModel(hours: 2, stoppingRate: 0)
        func meanDistance(_ grid: ElevationGrid) -> Double {
            let start = GridCell(row: grid.rows / 2, column: grid.columns / 2)
            let reached = distances(simulate(model, grid, from: start, walkers: 0..<4000), grid, from: start)
            return reached.reduce(0, +) / Double(reached.count)
        }
        let ratio = meanDistance(fine) / meanDistance(coarse)
        #expect(abs(ratio - 1) < 0.08, "\(ratio)")
    }

    @Test(arguments: [0.2, 2, 12]) func suggestedRadiusIsLargeEnough(hours: Double) {
        let model = WalkModel(hours: hours, stoppingRate: 0)
        let side = 2 * Int(model.suggestedRadius / 92) + 1
        let grid = makeGrid(rows: side, columns: side * 4 / 3)
        let start = GridCell(row: grid.rows / 2, column: grid.columns / 2)
        let map = simulate(model, grid, from: start, walkers: 0..<2000)
        #expect(map.outside <= 4)
    }

    /// Cells are only half as wide as high at 60° north. That must not make slopes to the north look steeper.
    @Test func slopesAreEquallySteepInAllDirections() {
        func spread(alongRows: Bool) -> (along: Double, across: Double) {
            let flat = makeGrid(rows: 121, columns: 241, north: 60)
            // An even slope of 0.6, uphill to the south or to the east.
            let rise = 0.6 * (alongRows ? flat.cellHeight : flat.cellWidth)
            let grid = makeGrid(rows: 121, columns: 241, north: 60) { row, column in
                Int((rise * Double(alongRows ? row : column)).rounded())
            }
            let map = simulate(
                WalkModel(hours: 2, stoppingRate: 0),
                grid,
                from: GridCell(row: 60, column: 120)
            )
            var squares = (rows: 0.0, columns: 0.0)
            for cell in grid.allCells {
                let count = Double(map[cell.row, cell.column])
                squares.rows += count * pow(Double(cell.row - 60) * grid.cellHeight, 2)
                squares.columns += count * pow(Double(cell.column - 120) * grid.cellWidth, 2)
            }
            let (rows, columns) = (squares.rows.squareRoot(), squares.columns.squareRoot())
            return alongRows ? (rows, columns) : (columns, rows)
        }
        let north = spread(alongRows: true)
        let east = spread(alongRows: false)
        #expect(abs(north.along / east.along - 1) < 0.08, "\(north) \(east)")
        #expect(abs(north.across / east.across - 1) < 0.08, "\(north) \(east)")
    }

    @Test func cliffsStopWalkers() {
        // A plateau surrounded by a drop of 1000 meters.
        let grid = makeGrid(rows: 61, columns: 61) { row, column in
            (20...40).contains(row) && (20...40).contains(column) ? 2000 : 1000
        }
        let map = simulate(WalkModel(hours: 5, stoppingRate: 0), grid, from: GridCell(row: 30, column: 30))
        #expect(map.outside == 0)
        for cell in grid.allCells where map[cell.row, cell.column] > 0 {
            #expect((20...40).contains(cell.row) && (20...40).contains(cell.column), "\(cell)")
        }
    }

    @Test func prefersEasyGround() {
        // Level to the west, steep to the east.
        let grid = makeGrid(rows: 101, columns: 101) { _, column in 1000 + max(0, column - 50) * 40 }
        let map = simulate(WalkModel(hours: 1), grid, from: GridCell(row: 50, column: 50))
        func count(_ isIncluded: (GridCell) -> Bool) -> Int {
            grid.allCells.filter(isIncluded).reduce(0) { $0 + Int(map[$1.row, $1.column]) }
        }
        let west = count { $0.column < 50 }
        let east = count { $0.column > 50 }
        #expect(Double(west) > 1.5 * Double(east), "west \(west), east \(east)")
    }

    @Test func countsWalkersThatLeave() {
        let grid = makeGrid(rows: 11, columns: 11)
        let map = simulate(
            WalkModel(hours: 10, persistence: 1000, stoppingRate: 0),
            grid,
            from: GridCell(row: 5, column: 5)
        )
        #expect(map.outside > 1900)
        #expect(map.total == 2000)
    }

    @Test func doesNotDependOnHowWalkersAreDivided() {
        let grid = makeGrid(rows: 80, columns: 120) { row, column in (row * 7 + column * 13) % 40 }
        let start = GridCell(row: 30, column: 70)
        let model = WalkModel(hours: 2)
        let whole = simulate(model, grid, from: start, walkers: 0..<1000)
        var parts = simulate(model, grid, from: start, walkers: 600..<1000)
        for range in [0..<1, 1..<350, 350..<600] {
            #expect(parts.add(simulate(model, grid, from: start, walkers: range)) == true)
        }
        #expect(parts == whole)
        #expect(simulate(model, grid, from: start, walkers: 0..<1000, seed: 2) != whole)
    }

    @Test func findsTheDensestBins() throws {
        var map = HeatMap(for: makeGrid(rows: 2, columns: 2))
        for _ in 0..<6 { map.count(row: 0, column: 1) }
        for _ in 0..<3 { map.count(row: 1, column: 0) }
        map.count(row: 1, column: 1)
        #expect(map.densestBins(containing: 0.5) == [false, true, false, false])
        #expect(map.densestBins(containing: 0.9) == [false, true, true, false])
        #expect(map.densestBins(containing: 1) == [false, true, true, true])
        #expect(
            try PropertyListDecoder().decode(HeatMap.self, from: PropertyListEncoder().encode(map)) == map
        )
    }
}
