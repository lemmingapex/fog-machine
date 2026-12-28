import Foundation

/// Runs tool code away from Swift's shared thread pool.
///
/// Tools are CPU-bound. On the shared pool they would occupy every thread and stop the node from answering its
/// peers until a piece finished.
final class ComputeExecutor: TaskExecutor {
    static let shared = ComputeExecutor()

    private let queue = DispatchQueue(
        label: "FogMachine.compute",
        qos: .userInitiated,
        attributes: .concurrent
    )

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

/// Limits how many pieces a node processes at once, across its own jobs and those of its peers.
actor SlotLimiter {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(slots: Int) { available = slots }

    func acquire() async {
        if available > 0 {
            available -= 1
        } else {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}
