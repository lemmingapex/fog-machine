import FogMachine
import FogTerrain
import Foundation
import Testing

@testable import FogTools

struct SearchAreaTests {
    private func input(walkers: Int = 3000, hours: Double = 1) -> SearchAreaTool.Input {
        let grid = hills(rows: 150, columns: 170)
        return SearchAreaTool.Input(
            grid: grid,
            start: grid.coordinate(of: GridCell(row: 70, column: 90)),
            model: WalkModel(hours: hours),
            walkers: walkers
        )
    }

    @Test func givesTheSameAnswerOnAnyNumberOfNodes() async throws {
        let alone = try await run(SearchAreaTool(), input: input(), nodes: 1)
        let together = try await run(SearchAreaTool(), input: input(), nodes: 4)
        #expect(alone.output == together.output)
        #expect(alone.output.heatMap.total == 3000)
        #expect(alone.statistics.pieces != together.statistics.pieces, "the job should be cut differently")
    }

    @Test func reportsPlausibleDistances() async throws {
        let area = try await run(SearchAreaTool(), input: input(), nodes: 1).output
        let half = try #require(area.distances.half)
        let most = try #require(area.distances.most)
        #expect(half > 0 && half < most)
        #expect(most <= WalkModel(hours: 1).maximumDistance + 200)
        #expect(area.outside == 0)
        #expect(area.overlay() != nil)
    }

    @Test func admitsWhenTheAreaIsTooSmall() async throws {
        var input = input(walkers: 1000, hours: 40)
        input.model.stoppingRate = 0
        let area = try await run(SearchAreaTool(), input: input, nodes: 1).output
        #expect(area.outside > 0.1)
        #expect(area.distances.most == nil)
    }

    @Test func splitsCoverEveryWalkerOnce() throws {
        for (walkers, pieces) in [(1, 8), (10, 3), (1000, 7), (5, 5)] {
            let works = try SearchAreaTool().split(input(walkers: walkers), into: pieces)
            #expect(works.flatMap { $0.first..<$0.first + $0.count } == Array(0..<walkers))
        }
    }

    @Test func rejectsInvalidInput() {
        var elsewhere = input()
        elsewhere.start = Coordinate(latitude: 0, longitude: 0)
        #expect(throws: ToolError.self) { try SearchAreaTool().split(elsewhere, into: 4) }
        #expect(throws: ToolError.self) { try SearchAreaTool().split(input(walkers: 0), into: 4) }
        let invalid = SearchAreaTool.Work(first: 2999, count: .max)
        #expect(throws: ToolError.self) { try SearchAreaTool().process(invalid, input: input()) }
    }

    /// Peers only call `process`, with whatever input they receive.
    @Test func refusesInvalidInputFromOthers() throws {
        let work = SearchAreaTool.Work(first: 0, count: 10)
        for (hours, walkers) in [(Double.infinity, 100), (.nan, 100), (1, Int.max)] {
            let input = input(walkers: walkers, hours: hours)
            #expect(throws: ToolError.self) { try SearchAreaTool().process(work, input: input) }
        }
    }
}
