import FogMachine
import FogTerrain
import FogTools
import SwiftUI

/// Shows where someone on foot could be by now.
struct SearchAreaView: View {
    struct Result: Sendable {
        let area: SearchArea
        let picture: TerrainMap.Picture?
        let id = UUID()
    }

    @Environment(AppModel.self) private var model
    @State private var runner = JobRunner<Result>()
    @State private var lastSeen = Coordinate(latitude: 39.72, longitude: -105.28)
    @State private var hours = 3.0
    @State private var walkers = 100_000

    private var walkModel: WalkModel { WalkModel(hours: hours) }
    private var area: GeoBounds? { GeoBounds(center: lastSeen, radius: walkModel.suggestedRadius) }

    var body: some View {
        let missing = area.map(model.missingTiles) ?? []
        MapScreen(
            map: TerrainMap(
                area: area,
                picture: runner.result?.picture,
                markers: [TerrainMap.Marker(coordinate: lastSeen, title: "Last seen here")]
            ) { move(to: $0) },
            onLocate: move,
            resultID: runner.result?.id
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Label(
                    "Demonstration only. Not validated against real searches.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.footnote.bold())
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.2), in: .rect(cornerRadius: 8))
                if let area = runner.result?.area, let statistics = runner.statistics {
                    results(area, statistics)
                    Divider()
                } else {
                    Text("Where could someone be who left on foot? Tap the map where they were last seen.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                LabeledSlider(title: "Time since then", value: $hours, range: 0.5...12, step: 0.5, unit: "h")
                LabeledContent("Simulated walks") {
                    Picker("Simulated walks", selection: $walkers) {
                        ForEach([10_000, 100_000, 1_000_000], id: \.self) {
                            Text($0, format: .number).tag($0)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        } footer: {
            MissingTilesView(missing: missing)
            if missing.isEmpty { JobControl(title: "Simulate", runner: runner, start: start) }
        }
        .task { await model.refreshTiles() }
    }

    private func move(to coordinate: Coordinate) {
        guard !runner.isRunning else { return }
        lastSeen = coordinate
        // The old picture belongs to the old place.
        runner.clear()
    }

    @ViewBuilder
    private func results(_ area: SearchArea, _ statistics: JobStatistics) -> some View {
        if let half = area.distances.half, let most = area.distances.most {
            Text("Half within \(kilometers(half)), 95% within \(kilometers(most))")
                .font(.headline)
                .accessibilityIdentifier("distances")
        }
        Legend(entries: [(.red, "50%"), (.orange, "75%"), (.yellow, "95%")])
        if area.outside > 0.01 {
            Text(
                "\(area.outside, format: .percent.precision(.fractionLength(0))) of walkers left the area, so the map is incomplete."
            )
            .foregroundStyle(.red)
        }
        StatisticsView(statistics: statistics)
        Text(
            "Considers slopes only. It knows nothing about paths, water, weather, or how lost people behave."
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private func kilometers(_ meters: Double) -> String {
        Measurement(value: meters / 1000, unit: UnitLength.kilometers)
            .formatted(
                .measurement(
                    width: .abbreviated,
                    usage: .asProvided,
                    numberFormatStyle: .number.precision(.fractionLength(1))
                )
            )
    }

    private func start() {
        guard let area else { return }
        runner.start { [model, lastSeen, walkModel, walkers] progress in
            let grid = try await model.tileStore.elevations(in: area, maximumCells: 1_000_000)
            let input = SearchAreaTool.Input(grid: grid, start: lastSeen, model: walkModel, walkers: walkers)
            let job = try await model.run(SearchAreaTool(), input: input, progress: progress)
            let picture = await draw(bounds: job.output.bounds) { job.output.overlay() }
            return (Result(area: job.output, picture: picture), job.statistics)
        }
    }
}
