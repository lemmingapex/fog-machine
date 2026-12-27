/// Decides which worker processes which piece of a job.
///
/// This is a plain value with no timers, networking or concurrency, so its behavior can be tested directly.
///
/// Workers pull pieces when they have room, so fast workers naturally do more. When nothing is left to hand out,
/// idle workers are given pieces that are overdue elsewhere, and whichever copy finishes first is used.
struct JobScheduler<Worker: Hashable> {
    struct Assignment: Equatable {
        let piece: Int
        /// Another worker is already processing this piece, but is taking too long.
        let isDuplicate: Bool
    }

    /// The worker that started the job. It is never limited by `maximumCopies`, so the job can always finish
    /// even if every other worker hangs.
    let local: Worker
    let pieceCount: Int
    let maximumCopies: Int

    /// Pieces nobody is working on, in the order they should be handed out.
    private var pending: [Int]
    /// Who is working on each unfinished piece.
    private var assignees: [Int: Set<Worker>] = [:]
    private var finished: Set<Int> = []
    /// Workers that failed at a piece and should not be given it again.
    private var refused: [Int: Set<Worker>] = [:]

    init(pieceCount: Int, local: Worker, maximumCopies: Int = 2) {
        self.pieceCount = pieceCount
        self.local = local
        self.maximumCopies = maximumCopies
        pending = Array((0..<pieceCount).reversed())
    }

    var isComplete: Bool { finished.count == pieceCount }
    var finishedCount: Int { finished.count }

    func load(of worker: Worker) -> Int {
        assignees.values.count { $0.contains(worker) }
    }

    /// Picks the next piece for a worker, or `nil` if there is nothing useful for it to do.
    ///
    /// - Parameter isOverdue: Whether a piece has been worked on for so long that it should be tried elsewhere.
    mutating func next(for worker: Worker, isOverdue: (Int) -> Bool) -> Assignment? {
        if let index = pending.lastIndex(where: { !hasRefused($0, worker) }) {
            let piece = pending.remove(at: index)
            assignees[piece] = [worker]
            return Assignment(piece: piece, isDuplicate: false)
        }

        let candidates = assignees.keys.filter { piece in
            let current = assignees[piece, default: []]
            return !current.contains(worker) && !hasRefused(piece, worker) && isOverdue(piece)
                && (worker == local || current.count < maximumCopies)
        }
        guard let piece = candidates.min(by: { (copies($0), $0) < (copies($1), $1) }) else { return nil }
        assignees[piece]?.insert(worker)
        return Assignment(piece: piece, isDuplicate: true)
    }

    /// Records a result.
    ///
    /// - Returns: `false` if the piece was already finished, unknown, or never given to this worker, in which case
    ///   the result must be ignored.
    mutating func complete(_ piece: Int, by worker: Worker) -> Bool {
        guard let current = assignees[piece], current.contains(worker) else { return false }
        assignees[piece] = nil
        finished.insert(piece)
        return true
    }

    /// Records that a worker could not process a piece. The piece goes to someone else.
    mutating func fail(_ piece: Int, by worker: Worker) {
        guard assignees[piece]?.contains(worker) == true else { return }
        refused[piece, default: []].insert(worker)
        release(piece, from: worker)
    }

    /// Takes back everything a worker was doing.
    mutating func remove(_ worker: Worker) {
        for piece in assignees.keys.sorted(by: >) where assignees[piece]?.contains(worker) == true {
            release(piece, from: worker)
        }
    }

    private mutating func release(_ piece: Int, from worker: Worker) {
        assignees[piece]?.remove(worker)
        if assignees[piece]?.isEmpty == true {
            assignees[piece] = nil
            pending.append(piece)
        }
    }

    private func copies(_ piece: Int) -> Int { assignees[piece]?.count ?? 0 }

    private func hasRefused(_ piece: Int, _ worker: Worker) -> Bool {
        refused[piece]?.contains(worker) == true
    }
}
