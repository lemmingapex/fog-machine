import Foundation

/// A device in a group of devices that help each other.
///
/// Create a node with the tools it supports, start it, and call ``run(_:input:progress:)``. The job is shared
/// with every connected peer that supports the same tool. With no peers, everything runs locally.
///
/// ```swift
/// let node = FogNode(name: "My Mac", transport: transport, tools: [MyTool()])
/// try await node.start()
/// let result = try await node.run(MyTool(), input: input)
/// ```
///
/// A node can be started once. To reconnect after ``stop()``, create a new node.
public actor FogNode {
    /// What this node tells its peers about itself.
    public nonisolated let info: PeerInfo

    private enum Phase { case idle, running, stopped }

    /// A connected peer.
    private struct Peer {
        let id: ConnectionID
        /// Known once the peer has introduced itself.
        var info: PeerInfo?
        let outbox: AsyncStream<Outgoing>.Continuation
        let sender: Task<Void, Never>
    }

    /// A message waiting to be sent. It is encoded only when its turn comes, away from the actor, because pieces
    /// can be large.
    private struct Outgoing: Sendable {
        /// The local job this message belongs to. If it can't be encoded, the job fails.
        var job: JobID?
        /// The piece this message hands out or returns. If it is too large to send, someone else has to do it.
        var piece: (job: JobID, number: Int)?
        let message: @Sendable () async throws -> Message
    }

    private let transport: any Transport
    private let tools: [ToolID: RegisteredTool]
    private let limiter: SlotLimiter
    private let clock = ContinuousClock()

    private var phase = Phase.idle
    private var receiver: Task<Void, Never>?
    private var connections: [PeerID: Peer] = [:]
    /// Jobs started on this node.
    private var jobs: [JobID: Job] = [:]
    /// Jobs started on other nodes that this node is helping with.
    private var hostedJobs: [HostedJob.Key: HostedJob] = [:]
    private var subscribers: [UUID: AsyncStream<FogEvent>.Continuation] = [:]

    /// - Parameters:
    ///   - name: Shown to other people in the group.
    ///   - transport: Connects this node to the others. Use each transport for one node only.
    ///   - tools: The tools this node can process work for.
    ///   - slots: How many pieces to process at once. Defaults to the number of processor cores.
    public init(name: String, transport: any Transport, tools: [any FogTool], slots: Int? = nil) {
        var registered: [ToolID: RegisteredTool] = [:]
        let slots = max(1, slots ?? ProcessInfo.processInfo.activeProcessorCount)
        for tool in tools {
            let (id, entry) = Self.register(tool, slots: slots)
            registered[id] = entry
        }
        self.transport = transport
        self.tools = registered
        limiter = SlotLimiter(slots: slots)
        info = PeerInfo(
            id: transport.localID,
            name: name,
            system: PeerInfo.currentSystem,
            slots: slots,
            tools: Set(registered.keys)
        )
    }

    private static func register<Tool: FogTool>(_ tool: Tool, slots: Int) -> (ToolID, RegisteredTool) {
        (Tool.id, RegisteredTool(tool, slots: slots))
    }

    deinit {
        receiver?.cancel()
        for connection in connections.values { connection.sender.cancel() }
        // Without this, peers would keep sending work to a node that no longer exists.
        Task { [transport] in await transport.stop() }
    }

    // MARK: Lifecycle

    /// Starts looking for peers and accepting work from them.
    public func start() async throws {
        guard phase == .idle else { throw FogError.notRunning }
        phase = .running
        let events = transport.events
        receiver = Task { [weak self] in
            for await event in events { await self?.handle(event) }
        }
        do {
            try await transport.start()
        } catch {
            await stop()
            throw error
        }
    }

    /// Leaves the group. Jobs running on this node throw ``FogError/notRunning``.
    public func stop() async {
        guard phase != .stopped else { return }
        phase = .stopped
        for job in jobs.values { finish(job, .failure(FogError.notRunning)) }
        for peer in connections.keys { dropPeer(peer) }
        receiver?.cancel()
        await transport.stop()
        for subscriber in subscribers.values { subscriber.finish() }
        subscribers = [:]
    }

    /// Connected peers, sorted by name.
    public var peers: [PeerInfo] {
        connections.values.compactMap(\.info).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// Peers joining and leaving, and log messages. Each call returns an independent stream.
    public func events() -> AsyncStream<FogEvent> {
        let (stream, continuation) = AsyncStream<FogEvent>.makeStream(bufferingPolicy: .bufferingNewest(1000))
        guard phase != .stopped else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    private func emit(_ event: FogEvent) {
        for subscriber in subscribers.values { subscriber.yield(event) }
    }

    // MARK: Running jobs

    /// Runs a job on this node and every connected peer that supports the tool.
    ///
    /// Peers that join while the job is running help too. If a peer leaves, its unfinished pieces are processed
    /// by the others. Cancelling the surrounding task cancels the job everywhere.
    ///
    /// - Parameters:
    ///   - tool: Describes the job. Peers use their own instance of the same tool.
    ///   - input: What to work on.
    ///   - progress: Called after each finished piece, on an arbitrary thread.
    /// - Throws: Any error thrown by the tool on this node, `CancellationError`, or ``FogError``.
    public func run<Tool: FogTool>(
        _ tool: Tool,
        input: Tool.Input,
        progress: (@Sendable (JobProgress) -> Void)? = nil
    ) async throws -> JobResult<Tool.Output> {
        guard phase == .running else { throw FogError.notRunning }
        let started = clock.now

        // Several pieces per slot, so that fast devices can take more of them than slow ones.
        let helpers = connections.values.compactMap(\.info).filter { $0.tools.contains(Tool.id) }
        let suggestedPieces =
            4
            * helpers.reduce(Tool.concurrency(slots: info.slots)) { $0 + Tool.concurrency(slots: $1.slots) }
        let works = try await withTaskExecutorPreference(ComputeExecutor.shared) {
            try tool.split(input, into: suggestedPieces)
        }
        try Task.checkCancellation()
        guard phase == .running else { throw FogError.notRunning }

        let job = Job(tool: tool, input: input, works: works, local: info, progress: progress)
        let id = job.id
        if !works.isEmpty {
            jobs[id] = job
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    job.continuation = continuation
                    job.ticker = Task { [weak self] in
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(200))
                            await self?.assignPieces(ofJob: id)
                        }
                    }
                    assignPieces(of: job)
                }
            } onCancel: {
                Task { await self.failJob(id, CancellationError()) }
            }
        }

        let partials = try job.partials.map { partial in
            guard let partial = partial as? Tool.Partial else { throw FogError.invalidPartial }
            return partial
        }
        let output = try await withTaskExecutorPreference(ComputeExecutor.shared) {
            try tool.merge(partials, input: input)
        }
        let statistics = JobStatistics(
            elapsedSeconds: started.duration(to: clock.now).seconds,
            pieces: works.count,
            contributions: job.contributions
        )
        return JobResult(output: output, statistics: statistics)
    }

    private func failJob(_ id: JobID, _ error: any Error) {
        if let job = jobs[id] { finish(job, .failure(error)) }
    }

    private func assignPieces(ofJob id: JobID) {
        if let job = jobs[id] { assignPieces(of: job) }
    }

    /// Gives work to every node that has room for more.
    private func assignPieces(of job: Job) {
        let now = clock.now
        while job.scheduler.load(of: info.id) < job.concurrency(info.slots),
            let piece = job.nextPiece(for: info.id, now: now)
        {
            processLocally(piece, of: job)
        }
        for (peer, connection) in connections {
            guard let peerInfo = connection.info, peerInfo.tools.contains(job.tool) else { continue }
            // One more than it can process, so it doesn't sit idle waiting for the next piece to arrive.
            while job.scheduler.load(of: peer) < job.concurrency(peerInfo.slots) + 1,
                let piece = job.nextPiece(for: peer, now: now)
            {
                if job.startedOn.insert(peer).inserted {
                    enqueue(
                        Outgoing(job: job.id) { [id = job.id, tool = job.tool, input = job.encodedInput()] in
                            .jobStart(job: id, tool: tool, input: try await input.value)
                        },
                        to: peer
                    )
                }
                enqueue(
                    Outgoing(job: job.id, piece: (job.id, piece)) { [id = job.id, encode = job.encodeWork] in
                        .work(job: id, piece: piece, payload: try encode(piece))
                    },
                    to: peer
                )
            }
        }
    }

    private func processLocally(_ piece: Int, of job: Job) {
        job.localTasks[piece] = Task(executorPreference: ComputeExecutor.shared) {
            [limiter, toolLimiter = tools[job.tool]?.limiter, clock, process = job.process, id = job.id] in
            await toolLimiter?.acquire()
            await limiter.acquire()
            let started = clock.now
            var result: Result<any Sendable, any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await process(piece))
            } catch {
                result = .failure(error)
            }
            let seconds = started.duration(to: clock.now).seconds
            await limiter.release()
            await toolLimiter?.release()
            await self.finishedLocally(piece, ofJob: id, result, seconds: seconds)
        }
    }

    private func finishedLocally(
        _ piece: Int,
        ofJob id: JobID,
        _ result: Result<any Sendable, any Error>,
        seconds: Double
    ) {
        // The task may have been cancelled because the job ended or a peer finished the piece first.
        guard let job = jobs[id], job.localTasks.removeValue(forKey: piece) != nil else { return }
        switch result {
        case .success(let partial): accept(partial, for: piece, of: job, from: info, seconds: seconds)
        case .failure(let error): finish(job, .failure(error))
        }
    }

    private func finishedRemotely(
        _ piece: Int,
        ofJob id: JobID,
        by peer: PeerID,
        _ result: Result<any Sendable, any Error>,
        seconds: Double
    ) {
        guard let job = jobs[id], let peerInfo = connections[peer]?.info else { return }
        switch result {
        case .success(let partial):
            accept(partial, for: piece, of: job, from: peerInfo, seconds: seconds)
        case .failure(let error):
            emit(.log("\(peerInfo.name) could not process piece \(piece): \(error)"))
            job.scheduler.fail(piece, by: peer)
            assignPieces(of: job)
        }
    }

    private func accept(
        _ partial: any Sendable,
        for piece: Int,
        of job: Job,
        from peer: PeerInfo,
        seconds: Double
    ) {
        guard job.scheduler.complete(piece, by: peer.id) else { return }
        job.localTasks.removeValue(forKey: piece)?.cancel()
        job.record(partial, for: piece, from: peer, seconds: seconds, now: clock.now)
        if job.scheduler.isComplete {
            finish(job, .success(()))
        } else {
            assignPieces(of: job)
        }
    }

    private func finish(_ job: Job, _ result: Result<Void, any Error>) {
        guard jobs.removeValue(forKey: job.id) != nil else { return }
        job.ticker?.cancel()
        for task in job.localTasks.values { task.cancel() }
        job.localTasks = [:]
        for peer in job.startedOn { send(.jobEnd(job: job.id), to: peer) }
        job.continuation?.resume(with: result)
        job.continuation = nil
    }

    // MARK: Peers

    private func handle(_ event: TransportEvent) {
        guard phase == .running else { return }
        switch event {
        case .connected(let connection): addPeer(connection)
        case .disconnected(let connection):
            if connections[connection.peer]?.id == connection { dropPeer(connection.peer) }
        case .log(let text): emit(.log(text))
        case .received(let data, let connection):
            let peer = connection.peer
            guard connections[peer]?.id == connection else { return }
            do {
                try handle(try WireCoder.decode(Message.self, from: data), from: peer)
            } catch {
                emit(.log("Disconnecting \(peer.short), which sent an invalid message: \(error)"))
                dropPeer(peer)
                Task { [transport] in await transport.disconnect(connection) }
            }
        }
    }

    private func addPeer(_ connection: ConnectionID) {
        let peer = connection.peer
        dropPeer(peer)
        // Messages go through a queue, so they stay in order and slow connections don't block the node.
        let (messages, outbox) = AsyncStream<Outgoing>.makeStream()
        let sender = Task(executorPreference: ComputeExecutor.shared) { [transport, weak self] in
            for await outgoing in messages {
                let data: Data
                do {
                    data = try WireCoder.encode(try await outgoing.message())
                } catch {
                    if let job = outgoing.job { await self?.failJob(job, error) }
                    continue
                }
                do {
                    try await transport.send(data, over: connection)
                } catch let error as TransportError where error.isTooLarge {
                    await self?.skipped(outgoing, over: connection, error)
                } catch {
                    if Task.isCancelled { return }
                    await self?.sendFailed(over: connection, error)
                }
            }
        }
        connections[peer] = Peer(id: connection, info: nil, outbox: outbox, sender: sender)
        send(.hello(info), to: peer)
    }

    /// A message was too large to send. The connection is still fine, so only the affected piece moves elsewhere.
    ///
    /// Nothing more is needed if it was the input of a job, because the peer refuses pieces of a job it doesn't know.
    private func skipped(_ outgoing: Outgoing, over connection: ConnectionID, _ error: any Error) {
        let peer = connection.peer
        guard connections[peer]?.id == connection else { return }
        emit(.log("Skipped a message to \(peer.short): \(error)"))
        guard let piece = outgoing.piece else { return }
        if outgoing.job != nil {
            finishedRemotely(piece.number, ofJob: piece.job, by: peer, .failure(error), seconds: 0)
        } else {
            send(.failure(job: piece.job, piece: piece.number, reason: "the result is too large"), to: peer)
        }
    }

    /// The peer won't get that message, so it can no longer be relied on.
    private func sendFailed(over connection: ConnectionID, _ error: any Error) async {
        guard connections[connection.peer]?.id == connection else { return }
        emit(.log("Lost \(connection.peer.short): \(error)"))
        dropPeer(connection.peer)
        await transport.disconnect(connection)
    }

    private func dropPeer(_ peer: PeerID) {
        guard let connection = connections.removeValue(forKey: peer) else { return }
        connection.outbox.finish()
        connection.sender.cancel()
        for (key, hosted) in hostedJobs where key.peer == peer {
            hosted.cancel()
            hostedJobs[key] = nil
        }
        for job in jobs.values {
            job.startedOn.remove(peer)
            job.scheduler.remove(peer)
            assignPieces(of: job)
        }
        if let peerInfo = connection.info { emit(.peerDisconnected(peerInfo)) }
    }

    private func send(_ message: Message, to peer: PeerID) {
        enqueue(Outgoing { message }, to: peer)
    }

    private func enqueue(_ outgoing: Outgoing, to peer: PeerID) {
        connections[peer]?.outbox.yield(outgoing)
    }

    private struct ProtocolViolation: Error { let reason: String }

    private func handle(_ message: Message, from peer: PeerID) throws {
        guard connections[peer] != nil else { return }
        if case .hello(let peerInfo) = message {
            guard peerInfo.id == peer, connections[peer]?.info == nil, (1...1024).contains(peerInfo.slots)
            else {
                throw ProtocolViolation(reason: "bad introduction")
            }
            connections[peer]?.info = peerInfo
            emit(.peerConnected(peerInfo))
            for job in jobs.values { assignPieces(of: job) }
            return
        }
        guard connections[peer]?.info != nil else { throw ProtocolViolation(reason: "no introduction") }

        switch message {
        case .hello:
            break
        case .jobStart(let id, let tool, let input):
            host(HostedJob.Key(peer: peer, job: id), tool: tool, input: input)
        case .work(let id, let piece, let payload):
            processForPeer(HostedJob.Key(peer: peer, job: id), piece: piece, payload: payload)
        case .jobEnd(let id):
            hostedJobs.removeValue(forKey: HostedJob.Key(peer: peer, job: id))?.cancel()
        case .result(let id, let piece, let payload, let seconds):
            guard let decode = jobs[id]?.decodePartial else { return }
            Task(executorPreference: ComputeExecutor.shared) {
                let result = Result { try decode(payload) }
                await self.finishedRemotely(piece, ofJob: id, by: peer, result, seconds: seconds)
            }
        case .failure(let id, let piece, let reason):
            let error = ProtocolViolation(reason: reason)
            finishedRemotely(piece, ofJob: id, by: peer, .failure(error), seconds: 0)
        }
    }

    // MARK: Helping peers

    private func host(_ key: HostedJob.Key, tool: ToolID, input: Data) {
        guard let tool = tools[tool], hostedJobs[key] == nil else { return }
        hostedJobs[key] = HostedJob(
            processor: Task(executorPreference: ComputeExecutor.shared) { try tool.makeProcessor(input) },
            limiter: tool.limiter
        )
    }

    private func processForPeer(_ key: HostedJob.Key, piece: Int, payload: Data) {
        guard let hosted = hostedJobs[key] else {
            send(.failure(job: key.job, piece: piece, reason: "unknown job"), to: key.peer)
            return
        }
        guard hosted.tasks[piece] == nil else { return }
        hosted.tasks[piece] = Task(executorPreference: ComputeExecutor.shared) {
            [limiter, toolLimiter = hosted.limiter, clock, processor = hosted.processor] in
            await toolLimiter.acquire()
            await limiter.acquire()
            let started = clock.now
            let reply: Message
            do {
                try Task.checkCancellation()
                let output = try await processor.value(payload)
                let seconds = started.duration(to: clock.now).seconds
                reply = .result(job: key.job, piece: piece, payload: output, seconds: seconds)
            } catch {
                reply = .failure(job: key.job, piece: piece, reason: String(describing: error))
            }
            await limiter.release()
            await toolLimiter.release()
            await self.finishedForPeer(key, piece: piece, reply: reply)
        }
    }

    private func finishedForPeer(_ key: HostedJob.Key, piece: Int, reply: Message) {
        // Nobody is waiting for the reply if the job ended or the peer left.
        guard hostedJobs[key]?.tasks.removeValue(forKey: piece) != nil else { return }
        enqueue(Outgoing(piece: (key.job, piece)) { reply }, to: key.peer)
    }
}

extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
