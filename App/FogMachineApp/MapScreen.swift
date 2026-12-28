import CoreLocation
import FogTerrain
import SwiftUI

/// The layout of the two map tabs: a map, a panel for results and settings, and a start button that stays visible.
struct MapScreen<Panel: View, Footer: View>: View {
    let map: TerrainMap
    /// Called with the position of this device when the person asks for it.
    let onLocate: (Coordinate) -> Void
    /// The panel scrolls back to the top when this changes, so that new results are visible.
    let resultID: UUID?
    @ViewBuilder let panel: Panel
    @ViewBuilder let footer: Footer

    @State private var isLocating = false
    @State private var locationProblem: String?
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var sizeClass
        private var isCompact: Bool { sizeClass == .compact }
    #else
        private let isCompact = false
    #endif

    var body: some View {
        GeometryReader { geometry in
            if isCompact && geometry.size.height > geometry.size.width {
                VStack(spacing: 0) {
                    mapWithButton
                    Divider()
                    controls.frame(height: geometry.size.height * 0.5)
                }
            } else {
                HStack(spacing: 0) {
                    controls.frame(width: 320)
                    Divider()
                    mapWithButton
                }
            }
        }
        .alert("Can't find your location", isPresented: Binding(presenting: $locationProblem)) {
        } message: {
            Text(locationProblem ?? "")
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            ScrollView { panel.padding() }.id(resultID)
            Divider()
            VStack(spacing: 6) { footer }.padding(.horizontal).padding(.vertical, 10)
        }
    }

    private var mapWithButton: some View {
        map.ignoresSafeArea(edges: isCompact ? .top : [])
            .overlay(alignment: .topTrailing) {
                Button(action: locate) {
                    Image(systemName: "location").frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                .background(.regularMaterial, in: .rect(cornerRadius: 8))
                .disabled(isLocating)
                .accessibilityLabel("Use My Location")
                .help("Use My Location")
                .padding()
            }
    }

    private func locate() {
        isLocating = true
        Task {
            defer { isLocating = false }
            do {
                onLocate(try await currentLocation())
            } catch {
                locationProblem = error.localizedDescription
            }
        }
    }
}

private struct LocationError: LocalizedError {
    static let unavailable = LocationError(errorDescription: "No position is available right now.")
    let errorDescription: String?
}

/// Asks for permission if needed, and returns the first position that is good enough to center a map on.
private func currentLocation() async throws -> Coordinate {
    try await withThrowingTaskGroup(of: Coordinate.self) { group in
        group.addTask { try await firstUsableLocation() }
        group.addTask {
            // Long enough to answer the question about permission.
            try await Task.sleep(for: .seconds(30))
            throw LocationError.unavailable
        }
        defer { group.cancelAll() }
        guard let location = try await group.next() else { throw LocationError.unavailable }
        return location
    }
}

private func firstUsableLocation() async throws -> Coordinate {
    let manager = CLLocationManager()
    if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    // The request is withdrawn if the manager goes away.
    defer { withExtendedLifetime(manager) {} }
    for try await update in CLLocationUpdate.liveUpdates() {
        if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted
        {
            throw LocationError(errorDescription: "Allow Fog Machine to use your location in Settings.")
        }
        // With only approximate location allowed, a better one never comes.
        if let location = update.location, location.horizontalAccuracy < 1000 || update.accuracyLimited {
            return Coordinate(
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude
            )
        }
    }
    throw LocationError.unavailable
}

/// A slider with its name and current value.
struct LabeledSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value.formatted()) \(unit)").foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityHidden(true)
            Slider(value: $value, in: range, step: step) { Text(title) }
                .labelsHidden()
                .accessibilityValue("\(value.formatted()) \(unit)")
        }
    }
}

struct Legend: View {
    let entries: [(color: SwiftUI.Color, text: LocalizedStringKey)]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(entries.indices, id: \.self) { index in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3).fill(entries[index].color).frame(width: 14, height: 14)
                    Text(entries[index].text)
                }
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }
}

/// Offers to download elevation data that an area needs.
struct MissingTilesView: View {
    let missing: [TileID]
    @Environment(AppModel.self) private var model
    @State private var isDownloading = false
    @State private var problem: String?

    var body: some View {
        if !missing.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("No elevation data for this area", systemImage: "square.dashed").font(.headline)
                Text(
                    """
                    Downloading \(missing.map(\.description).formatted()) tells the server, hosted by Amazon Web \
                    Services, which area you are interested in.
                    """
                )
                .font(.footnote)
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
                Button(action: download) {
                    if isDownloading {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Downloading…")
                        }
                    } else {
                        Text("Download About \(missing.count * 8) MB")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isDownloading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.yellow.opacity(0.15), in: .rect(cornerRadius: 10))
        }
    }

    private func download() {
        isDownloading = true
        problem = nil
        Task {
            do {
                for tile in missing { try await model.tileStore.download(tile) }
            } catch {
                problem = error.localizedDescription
            }
            await model.refreshTiles()
            isDownloading = false
        }
    }
}
