import Foundation

/// The state of a job that was started on this node. Only used from within ``FogNode``.
final class Job {
    let id = JobID()
    let tool: ToolID
    /// How many pieces a device with a given number of slots processes at once.
    let concurrency: @Sendable (_ slots: Int) -> Int
    let process: @Sendable (Int) async throws -> any Sendable
    let encodeWork: @Sendable (Int) throws -> Data
    let decodePartial: @Sendable (Data) throws -> any Sendable

    var scheduler: JobScheduler<PeerID>
    var continuation: CheckedContinuation<Void, any Error>?
    var ticker: Task<Void, Never>?
    var localTasks: [Int: Task<Void, Never>] = [:]
    /// Peers that have received the job's input.
    var startedOn: Set<PeerID> = []
    private(set) var partials: [(any Sendable)?]
    private(set) var contributions: [PeerID: JobStatistics.Contribution] = [:]

    private let makeInputData: @Sendable () throws -> Data
    private var inputData: Task<Data, any Error>?
    private let progress: (@Sendable (JobProgress) -> Void)?

    /// When each piece was last handed out to its first worker.
    private var startTimes: [Int: ContinuousClock.Instant] = [:]
    private var totalTurnaround = 0.0

    init<Tool: FogTool>(
        tool: Tool,
        input: Tool.Input,
        works: [Tool.Work],
        local: PeerInfo,
        progress: (@Sendable (JobProgress) -> Void)?
    ) {
        self.tool = Tool.id
        concurrency = Tool.concurrency
        self.progress = progress
        process = { try await tool.process(works[$0], input: input) }
        encodeWork = { try WireCoder.encode(works[$0]) }
        decodePartial = { try WireCoder.decode(Tool.Partial.self, from: $0) }
        makeInputData = { try WireCoder.encode(input) }
        scheduler = JobScheduler(pieceCount: works.count, local: local.id)
        partials = Array(repeating: nil, count: works.count)
    }

    /// The input is encoded once, however many peers it is sent to.
    func encodedInput() -> Task<Data, any Error> {
        if let inputData { return inputData }
        let task = Task(executorPreference: ComputeExecutor.shared) { [makeInputData] in try makeInputData() }
        inputData = task
        return task
    }

    func nextPiece(for worker: PeerID, now: ContinuousClock.Instant) -> Int? {
        let finished = Double(scheduler.finishedCount)
        // Until something has finished there is nothing to compare with, so allow a generous fixed time.
        let limit = finished == 0 ? 5 : max(0.25, 2 * totalTurnaround / finished)
        let assignment = scheduler.next(for: worker) { piece in
            guard let started = startTimes[piece] else { return false }
            return started.duration(to: now).seconds > limit
        }
        guard let assignment else { return nil }
        if !assignment.isDuplicate { startTimes[assignment.piece] = now }
        return assignment.piece
    }

    func record(
        _ partial: any Sendable,
        for piece: Int,
        from peer: PeerInfo,
        seconds: Double,
        now: ContinuousClock.Instant
    ) {
        partials[piece] = partial
        totalTurnaround += startTimes[piece]?.duration(to: now).seconds ?? 0
        contributions[
            peer.id,
            default: JobStatistics.Contribution(name: peer.name, pieces: 0, computeSeconds: 0)
        ].pieces += 1
        contributions[peer.id]?.computeSeconds += seconds
        progress?(
            JobProgress(
                finishedPieces: scheduler.finishedCount,
                totalPieces: scheduler.pieceCount,
                piecesByPeer: contributions.mapValues(\.pieces)
            )
        )
    }
}

/// The state of a job that another node started and this node is helping with. Only used from within ``FogNode``.
final class HostedJob {
    struct Key: Hashable {
        let peer: PeerID
        let job: JobID
    }

    let processor: Task<RegisteredTool.Processor, any Error>
    let limiter: SlotLimiter
    var tasks: [Int: Task<Void, Never>] = [:]

    init(processor: Task<RegisteredTool.Processor, any Error>, limiter: SlotLimiter) {
        self.processor = processor
        self.limiter = limiter
    }

    func cancel() {
        processor.cancel()
        for task in tasks.values { task.cancel() }
        tasks = [:]
    }
}
