import Foundation
import Testing

@testable import FogTerrain

struct LineOfSightTests {
    private func visible(
        _ sight: LineOfSight,
        from observer: GridCell,
        in grid: ElevationGrid
    ) -> Set<GridCell> {
        let cells = grid.allCells
        let bitmap = sight.visibility(of: cells, from: observer, in: grid)
        return Set(cells.enumerated().filter { bitmap.contains($0.offset) }.map(\.element))
    }

    @Test func seesEverythingInRangeOnFlatGround() {
        let grid = makeGrid(rows: 31, columns: 47)
        // Off center and with cells that aren't square, which the old implementation mixed up.
        let observer = GridCell(row: 5, column: 40)
        let seen = visible(LineOfSight(range: 1500), from: observer, in: grid)
        let expected = grid.allCells.filter {
            hypot(Double($0.row - 5) * grid.cellHeight, Double($0.column - 40) * grid.cellWidth) <= 1500
        }
        #expect(seen == Set(expected))
        #expect(!seen.isEmpty)
    }

    @Test func wallsHideWhatIsBehindThem() {
        let grid = makeGrid(rows: 21, columns: 41) { _, column in column == 20 ? 1100 : 1000 }
        let seen = visible(LineOfSight(range: 100_000), from: GridCell(row: 10, column: 5), in: grid)
        for cell in grid.allCells { #expect(seen.contains(cell) == (cell.column <= 20), "\(cell)") }
    }

    @Test func wallsWorkInEveryDirection() {
        // The same scene, rotated four times.
        let observer = GridCell(row: 20, column: 20)
        let sight = LineOfSight(range: 100_000)
        let scenes: [(ElevationGrid, (GridCell) -> Bool)] = [
            (makeGrid(rows: 41, columns: 41) { row, _ in row == 10 ? 1100 : 1000 }, { $0.row >= 10 }),
            (makeGrid(rows: 41, columns: 41) { row, _ in row == 30 ? 1100 : 1000 }, { $0.row <= 30 }),
            (
                makeGrid(rows: 41, columns: 41) { _, column in column == 10 ? 1100 : 1000 },
                { $0.column >= 10 }
            ),
            (
                makeGrid(rows: 41, columns: 41) { _, column in column == 30 ? 1100 : 1000 },
                { $0.column <= 30 }
            ),
        ]
        for (grid, isVisible) in scenes {
            #expect(visible(sight, from: observer, in: grid) == Set(grid.allCells.filter(isVisible)))
        }
    }

    @Test func heightHelps() {
        let grid = makeGrid(rows: 1, columns: 41) { _, column in column == 20 ? 1010 : 1000 }
        let observer = GridCell(row: 0, column: 10)
        let far = GridCell(row: 0, column: 30)
        #expect(!visible(LineOfSight(observerHeight: 2, range: 1e5), from: observer, in: grid).contains(far))
        #expect(visible(LineOfSight(observerHeight: 30, range: 1e5), from: observer, in: grid).contains(far))
        #expect(
            visible(LineOfSight(observerHeight: 2, targetHeight: 30, range: 1e5), from: observer, in: grid)
                .contains(far)
        )
    }

    @Test func theHorizonLimitsTheView() {
        let grid = makeGrid(rows: 1, columns: 400, north: 0.0)
        let seen = visible(
            LineOfSight(observerHeight: 10, range: 1e6, refraction: 0),
            from: GridCell(row: 0, column: 0),
            in: grid
        )
        // The horizon is at the square root of 2 * radius * height, about 11.3 km for 10 m.
        let farthest = Double(seen.map(\.column).max() ?? 0) * grid.cellWidth
        #expect(abs(farthest - 11_288) < 2 * grid.cellWidth)
    }

    @Test func isSymmetric() {
        // If A sees B then B sees A, provided both are equally high above the ground.
        var random = SplitMix64(seed: 1, stream: 1)
        let heights = (0..<30 * 25).map { _ in Int(random.unit() * 60) }
        let grid = makeGrid(rows: 30, columns: 25) { row, column in heights[row * 25 + column] }
        let sight = LineOfSight(observerHeight: 10, targetHeight: 10, range: 1e5)
        var differences = 0
        for _ in 0..<2000 {
            let a = GridCell(row: Int(random.unit() * 30), column: Int(random.unit() * 25))
            let b = GridCell(row: Int(random.unit() * 30), column: Int(random.unit() * 25))
            let there = sight.visibility(of: [b], from: a, in: grid).contains(0)
            let back = sight.visibility(of: [a], from: b, in: grid).contains(0)
            if there != back { differences += 1 }
        }
        #expect(differences == 0)
    }

    /// Compares with a slow and obvious implementation that samples the line very densely.
    @Test func agreesWithDenseSampling() {
        var random = SplitMix64(seed: 2, stream: 1)
        let grid = makeGrid(rows: 40, columns: 60) { row, column in
            Int(1000 + 80 * sin(Double(row) / 4) * cos(Double(column) / 5))
        }
        let sight = LineOfSight(observerHeight: 5, targetHeight: 1, range: 1e5, refraction: 1)
        func ground(_ row: Double, _ column: Double) -> Double {
            let r = min(Int(row), grid.rows - 2)
            let c = min(Int(column), grid.columns - 2)
            let (y, x) = (row - Double(r), column - Double(c))
            let top = Double(grid[r, c]) * (1 - x) + Double(grid[r, c + 1]) * x
            let bottom = Double(grid[r + 1, c]) * (1 - x) + Double(grid[r + 1, c + 1]) * x
            return top * (1 - y) + bottom * y
        }
        var agreements = 0
        let trials = 4000
        for _ in 0..<trials {
            let a = GridCell(row: Int(random.unit() * 40), column: Int(random.unit() * 60))
            let b = GridCell(row: Int(random.unit() * 40), column: Int(random.unit() * 60))
            let start = Double(grid[a]) + 5
            let end = Double(grid[b]) + 1
            let isClear = (1..<500).allSatisfy { step in
                let t = Double(step) / 500
                let row = Double(a.row) + t * Double(b.row - a.row)
                let column = Double(a.column) + t * Double(b.column - a.column)
                return ground(row, column) <= start + t * (end - start) + 1e-9
            }
            if sight.visibility(of: [b], from: a, in: grid).contains(0) == isClear { agreements += 1 }
        }
        #expect(Double(agreements) / Double(trials) > 0.97)
    }
}

struct BitmapTests {
    @Test func countsAndCombines() throws {
        var a = Bitmap(count: 130)
        var b = Bitmap(count: 130)
        for index in [0, 63, 64, 129] { a.insert(index) }
        for index in [63, 100] { b.insert(index) }
        #expect(a.population == 4)
        #expect(a.contains(129) && !a.contains(128))
        #expect(a.populationExcluding(b) == 3)
        #expect(b.populationExcluding(a) == 1)
        a.formUnion(b)
        #expect(a.population == 5)
        #expect(try PropertyListDecoder().decode(Bitmap.self, from: PropertyListEncoder().encode(a)) == a)
    }

    @Test(arguments: [
        #"{"count":65,"words":"AAAAAAAAAAA="}"#, #"{"count":-1,"words":""}"#,
        #"{"count":9223372036854775807,"words":""}"#,
    ])
    func rejectsInconsistentData(_ json: String) {
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Bitmap.self, from: Data(json.utf8)) }
    }
}
