import FogMachine
import Observation
import SwiftUI

/// Runs one job at a time for a view, and keeps track of its progress and result.
@Observable
final class JobRunner<Result: Sendable> {
    private(set) var result: Result?
    private(set) var statistics: JobStatistics?
    private(set) var progress: JobProgress?
    private(set) var isRunning = false
    var problem: String?

    private var task: Task<Void, Never>?

    // Not needed by the app, but without it the compiler of Xcode 26 crashes in optimized builds:
    // https://github.com/swiftlang/swift/issues/90150
    deinit {}

    typealias ProgressHandler = @Sendable (JobProgress) -> Void

    /// - Parameter job: Does the work and returns the result along with the statistics to show.
    func start(_ job: @escaping (@escaping ProgressHandler) async throws -> (Result, JobStatistics)) {
        guard !isRunning else { return }
        isRunning = true
        progress = nil
        problem = nil
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                isRunning = false
                task = nil
            }
            do {
                let (result, statistics) = try await job { progress in
                    Task { @MainActor in self.update(progress) }
                }
                self.result = result
                self.statistics = statistics
            } catch is CancellationError {
                // Whoever cancelled the job knows already.
            } catch FogError.notRunning {
                problem =
                    "The job stopped because this device left its group or the app was in the background."
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    func cancel() { task?.cancel() }

    func clear() {
        guard !isRunning else { return }
        result = nil
        statistics = nil
    }

    private func update(_ new: JobProgress) {
        // Updates can arrive out of order, and after the job has ended.
        if isRunning, new.finishedPieces > progress?.finishedPieces ?? 0 { progress = new }
    }
}

/// The start button, which turns into a progress bar while the job is running. Also shows why a job failed.
struct JobControl<Result: Sendable>: View {
    let title: LocalizedStringKey
    let runner: JobRunner<Result>
    let start: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        if let problem = runner.problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        if runner.isRunning {
            HStack {
                ProgressView(value: runner.progress?.fraction ?? 0)
                    .accessibilityLabel("Progress")
                Button("Cancel", role: .cancel) { runner.cancel() }
            }
        } else {
            Button(action: start) { Text(title).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("start")
            if !model.peers.isEmpty {
                Text("Shared with ^[\(model.peers.count) other device](inflect: true)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Shows how long a job took and which devices did the work.
struct StatisticsView: View {
    let statistics: JobStatistics

    var body: some View {
        let contributions = statistics.contributions.sorted {
            ($0.value.pieces, $0.key) > ($1.value.pieces, $1.key)
        }
        VStack(alignment: .leading, spacing: 4) {
            Text(
                "Finished in \(statistics.elapsedSeconds, format: .number.precision(.significantDigits(2))) seconds"
            )
            if contributions.count > 1 {
                ForEach(contributions, id: \.key) { _, contribution in
                    let share = Double(contribution.pieces) / Double(max(1, statistics.pieces))
                    HStack {
                        Text(contribution.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        ProgressView(value: share).frame(width: 80).accessibilityHidden(true)
                        Text(share, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("statistics")
    }
}
