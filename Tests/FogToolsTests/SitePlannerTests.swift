import FogMachine
import FogTerrain
import Foundation
import Testing

@testable import FogTools

struct SitePlannerTests {
    @Test func findsTheOnlyHill() async throws {
        // Flat but for rows of walls that hide everything from the ground, and one tall hill.
        let grid = makeGrid(rows: 60, columns: 60) { row, column in
            (row, column) == (31, 17) ? 3000 : (row % 6 == 0 || column % 6 == 0) ? 1050 : 1000
        }
        let input = SitePlannerTool.Input(
            grid: grid,
            sight: LineOfSight(range: 50_000),
            sites: 1,
            candidates: 100
        )
        let plan = try await run(SitePlannerTool(), input: input, nodes: 1).output
        #expect(plan.sites.first?.coordinate == grid.coordinate(of: GridCell(row: 31, column: 17)))
        #expect(plan.sites.first?.elevation == 3000)
        #expect(plan.coverage > 0.5)
    }

    @Test func putsOneSiteInEachValley() async throws {
        // Two valleys, separated by a ridge that can't be used because it is outside the candidates' reach.
        let grid = makeGrid(rows: 40, columns: 81) { _, column in column == 40 ? 2000 : 1000 }
        let tool = SitePlannerTool()
        let input = SitePlannerTool.Input(
            grid: grid,
            sight: LineOfSight(range: 1e5),
            sites: 5,
            targets: 1_000_000
        )
        let west = GridCell(row: 20, column: 10)
        let east = GridCell(row: 20, column: 70)
        let partial = try tool.process([west, east], input: input)
        let plan = try tool.merge([partial], input: input)
        // Three more sites were requested, but there is nothing left to cover.
        #expect(plan.sites.count == 2)
        #expect(plan.coverage == 1)
        #expect(plan.sites.map(\.addedCoverage).reduce(0, +) == plan.coverage)
        #expect(plan.sitesInView[0] == 1 && plan.sitesInView[40] == 2)
    }

    @Test func givesTheSameAnswerOnAnyNumberOfNodes() async throws {
        let input = SitePlannerTool.Input(
            grid: hills(rows: 90, columns: 130),
            sight: LineOfSight(observerHeight: 5, range: 3000),
            sites: 4,
            candidates: 200,
            targets: 3000
        )
        let alone = try await run(SitePlannerTool(), input: input, nodes: 1)
        let together = try await run(SitePlannerTool(), input: input, nodes: 4)
        #expect(alone.output == together.output)
        #expect(alone.output.sites.count == 4)
        #expect(alone.statistics.pieces != together.statistics.pieces, "the job should be cut differently")
    }

    @Test func choosesOneCandidatePerBlock() {
        let grid = hills(rows: 100, columns: 60)
        let candidates = SitePlannerTool.candidates(in: grid, count: 60)
        #expect(candidates.count == 60)
        #expect(Set(candidates).count == 60)
        let best = candidates.max { grid[$0] < grid[$1] }
        #expect(best.map { grid[$0] } == grid.elevations.max())
    }

    @Test(arguments: [1, 7, 100, 5999, 6000, 1_000_000])
    func targetsStayInsideTheGrid(_ count: Int) {
        let grid = makeGrid(rows: 100, columns: 60)
        let targets = TargetGrid(grid, count: count)
        #expect(targets.cells.count == targets.rows * targets.columns)
        #expect(targets.cells.allSatisfy(grid.contains))
        #expect(targets.cells.count <= max(count, 1) * 2)
    }

    @Test func overlayLinesUpWithTheMap() async throws {
        // 100 rows don't divide evenly into blocks of 7. The overlay must cover the blocks, not the grid.
        let grid = makeGrid(rows: 100, columns: 100)
        let targets = TargetGrid(grid, count: 225)
        #expect(targets.spacing == 7 && targets.rows == 15)
        let bounds = try #require(grid.bounds(rows: 15, columns: 15, blockSize: 7))
        for (index, cell) in targets.cells.enumerated() {
            let coordinate = grid.coordinate(of: cell)
            let row = Int((bounds.north - coordinate.latitude) / (bounds.north - bounds.south) * 15)
            let column = Int((coordinate.longitude - bounds.west) / (bounds.east - bounds.west) * 15)
            #expect(row * 15 + column == index)
        }
        let input = SitePlannerTool.Input(grid: grid, sight: LineOfSight(range: 2000), sites: 1, targets: 225)
        let plan = try await run(SitePlannerTool(), input: input, nodes: 1).output
        #expect(plan.bounds == bounds)
        #expect(plan.overlay(background: grid)?.width == 900)
    }

    @Test func rejectsInvalidInput() throws {
        let tool = SitePlannerTool()
        let grid = makeGrid(rows: 5, columns: 5)
        let good = SitePlannerTool.Input(grid: grid, sight: LineOfSight(range: 100))
        var bad = good
        bad.sites = 0
        #expect(throws: ToolError.self) { try tool.split(bad, into: 4) }
        #expect(throws: ToolError.self) { try tool.process([GridCell(row: 9, column: 0)], input: good) }
        let partial = SitePlannerTool.Partial(candidates: [GridCell(row: 0, column: 0)], coverage: [])
        #expect(throws: FogError.invalidPartial) { try tool.merge([partial], input: good) }
    }

    /// Peers only call `process`, with whatever input they receive.
    @Test func refusesInvalidInputFromOthers() throws {
        var input = SitePlannerTool.Input(grid: hills(rows: 9, columns: 9), sight: LineOfSight(range: 100))
        input.targets = 0
        #expect(throws: ToolError.self) {
            try SitePlannerTool().process([GridCell(row: 0, column: 0)], input: input)
        }
    }
}
