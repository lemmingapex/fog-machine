import FogMachine
import FogTerrain
import FogTools
import SwiftUI

/// Finds the best places for radios or lookouts.
struct PlanView: View {
    struct Result: Sendable {
        let plan: SitePlan
        let picture: TerrainMap.Picture?
        let id = UUID()
    }

    @Environment(AppModel.self) private var model
    @State private var runner = JobRunner<Result>()
    @State private var center = Coordinate(latitude: 39.72, longitude: -105.28)
    @State private var radius = 8.0
    @State private var sites = 3
    @State private var height = 5.0
    @State private var range = 10.0

    private var area: GeoBounds? { GeoBounds(center: center, radius: radius * 1000) }

    var body: some View {
        let missing = area.map(model.missingTiles) ?? []
        MapScreen(
            map: TerrainMap(area: area, picture: runner.result?.picture, markers: markers) { move(to: $0) },
            onLocate: move,
            resultID: runner.result?.id
        ) {
            VStack(alignment: .leading, spacing: 14) {
                if let plan = runner.result?.plan, let statistics = runner.statistics {
                    results(plan, statistics)
                    Divider()
                } else {
                    Text("Find the best places for radios or lookouts. Tap the map to move the area.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Stepper("Sites: \(sites)", value: $sites, in: 1...12)
                LabeledSlider(title: "Height above ground", value: $height, range: 1...50, unit: "m")
                LabeledSlider(title: "Range", value: $range, range: 1...40, unit: "km")
                LabeledSlider(title: "Area radius", value: $radius, range: 2...25, unit: "km")
            }
        } footer: {
            MissingTilesView(missing: missing)
            if missing.isEmpty { JobControl(title: "Plan Sites", runner: runner, start: start) }
        }
        .task { await model.refreshTiles() }
    }

    private func move(to coordinate: Coordinate) {
        guard !runner.isRunning else { return }
        center = coordinate
        // The old picture belongs to the old place.
        runner.clear()
    }

    private var markers: [TerrainMap.Marker] {
        (runner.result?.plan.sites ?? []).enumerated().map { index, site in
            TerrainMap.Marker(
                coordinate: site.coordinate,
                title: "Site \(index + 1), \(site.elevation) m",
                label: String(index + 1)
            )
        }
    }

    @ViewBuilder
    private func results(_ plan: SitePlan, _ statistics: JobStatistics) -> some View {
        Text("\(plan.coverage, format: .percent.precision(.fractionLength(0))) of the area covered")
            .font(.headline)
            .accessibilityIdentifier("coverage")
        Legend(entries: [(.green, "One site"), (.blue, "Several sites")])
        ForEach(plan.sites.indices, id: \.self) { index in
            let site = plan.sites[index]
            HStack(alignment: .firstTextBaseline) {
                Text("\(index + 1)").bold().frame(width: 20)
                VStack(alignment: .leading) {
                    Text(
                        verbatim: String(
                            format: "%.5f, %.5f",
                            site.coordinate.latitude,
                            site.coordinate.longitude
                        )
                    )
                    .monospacedDigit()
                    .textSelection(.enabled)
                    Text(
                        "\(site.elevation) m, adds \(site.addedCoverage, format: .percent.precision(.fractionLength(0)))"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
        }
        StatisticsView(statistics: statistics)
        Text("Considers terrain only. Buildings and trees are not included.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func start() {
        guard let area else { return }
        let sight = LineOfSight(observerHeight: height, targetHeight: 1.5, range: range * 1000)
        runner.start { [model, sites] progress in
            let grid = try await model.tileStore.elevations(in: area, maximumCells: 1_000_000)
            let input = SitePlannerTool.Input(grid: grid, sight: sight, sites: sites)
            let job = try await model.run(SitePlannerTool(), input: input, progress: progress)
            let picture = await draw(bounds: job.output.bounds) { job.output.overlay() }
            return (Result(plan: job.output, picture: picture), job.statistics)
        }
    }
}

/// Draws an overlay without holding up the interface.
@concurrent
nonisolated func draw(
    bounds: GeoBounds?,
    _ overlay: @Sendable () -> CGImage?
) async -> TerrainMap.Picture? {
    guard let bounds, let image = overlay() else { return nil }
    return TerrainMap.Picture(image: image, bounds: bounds)
}
