import Testing

@testable import FogMachine

struct JobSchedulerTests {
    private func drain(_ scheduler: inout JobScheduler<String>, _ worker: String, overdue: Bool = false)
        -> [Int]
    {
        var pieces: [Int] = []
        while let assignment = scheduler.next(for: worker, isOverdue: { _ in overdue }) {
            pieces.append(assignment.piece)
        }
        return pieces
    }

    @Test func handsOutEachPieceOnceInOrder() {
        var scheduler = JobScheduler(pieceCount: 4, local: "me")
        let result1 = scheduler.next(for: "me", isOverdue: { _ in true })
        #expect(result1 == .init(piece: 0, isDuplicate: false))
        #expect(drain(&scheduler, "a") == [1, 2, 3])
        #expect(drain(&scheduler, "b") == [])
        #expect(scheduler.load(of: "a") == 3)
    }

    @Test func completesWhenAllPiecesAreDone() {
        var scheduler = JobScheduler(pieceCount: 2, local: "me")
        _ = drain(&scheduler, "me")
        let result2 = scheduler.complete(0, by: "me")
        #expect(result2)
        #expect(!scheduler.isComplete)
        let result3 = scheduler.complete(1, by: "me")
        #expect(result3)
        #expect(scheduler.isComplete)
    }

    @Test func requeuesPiecesOfWorkersThatLeave() {
        var scheduler = JobScheduler(pieceCount: 3, local: "me")
        _ = drain(&scheduler, "a")
        let result4 = scheduler.complete(1, by: "a")
        #expect(result4)
        scheduler.remove("a")
        #expect(drain(&scheduler, "me") == [0, 2])
    }

    @Test func duplicatesOnlyOverduePieces() {
        var scheduler = JobScheduler(pieceCount: 2, local: "me")
        _ = drain(&scheduler, "slow")
        let result5 = scheduler.next(for: "me", isOverdue: { _ in false })
        #expect(result5 == nil)
        let result6 = scheduler.next(for: "me", isOverdue: { $0 == 1 })
        #expect(result6 == .init(piece: 1, isDuplicate: true))
        let result7 = scheduler.next(for: "slow", isOverdue: { _ in true })
        #expect(result7 == nil, "a worker never gets the same piece twice")
    }

    @Test func limitsCopiesExceptForTheLocalWorker() {
        var scheduler = JobScheduler(pieceCount: 1, local: "me")
        #expect(drain(&scheduler, "a", overdue: true) == [0])
        #expect(drain(&scheduler, "b", overdue: true) == [0])
        #expect(drain(&scheduler, "c", overdue: true) == [])
        #expect(drain(&scheduler, "me", overdue: true) == [0])
    }

    @Test func usesOnlyTheFirstResult() {
        var scheduler = JobScheduler(pieceCount: 2, local: "me")
        _ = drain(&scheduler, "a")
        _ = drain(&scheduler, "me", overdue: true)
        let result8 = scheduler.complete(0, by: "me")
        #expect(result8)
        let result9 = scheduler.complete(0, by: "a")
        #expect(!result9)
        #expect(scheduler.finishedCount == 1)
    }

    @Test func ignoresResultsNobodyAskedFor() {
        var scheduler = JobScheduler(pieceCount: 2, local: "me")
        let result10 = scheduler.complete(0, by: "a")
        #expect(!result10)
        let result11 = scheduler.complete(99, by: "a")
        #expect(!result11)
        #expect(scheduler.finishedCount == 0)
    }

    @Test func givesFailedPiecesToSomeoneElse() {
        var scheduler = JobScheduler(pieceCount: 1, local: "me")
        _ = drain(&scheduler, "a")
        scheduler.fail(0, by: "a")
        #expect(drain(&scheduler, "a") == [])
        #expect(drain(&scheduler, "me") == [0])
    }

    @Test func removingOneOfTwoWorkersKeepsThePieceAssigned() {
        var scheduler = JobScheduler(pieceCount: 1, local: "me")
        _ = drain(&scheduler, "a")
        _ = drain(&scheduler, "me", overdue: true)
        scheduler.remove("a")
        #expect(drain(&scheduler, "b") == [])
        let result12 = scheduler.complete(0, by: "me")
        #expect(result12)
        #expect(scheduler.isComplete)
    }

    @Test func emptyJobIsComplete() {
        #expect(JobScheduler(pieceCount: 0, local: "me").isComplete)
    }
}
