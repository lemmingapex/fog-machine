import FogTerrain
import MapKit
import SwiftUI

/// A map that can show images and report taps. SwiftUI's own map can't display image overlays.
struct TerrainMap {
    struct Picture: Equatable {
        let id = UUID()
        let image: CGImage
        let bounds: GeoBounds
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    }

    struct Marker: Hashable {
        let coordinate: Coordinate
        let title: String
        /// One or two characters to show inside the marker, or `nil` for a plain pin.
        var label: String?
    }

    /// The area that will be computed.
    var area: GeoBounds?
    var picture: Picture?
    var markers: [Marker] = []
    let onTap: (Coordinate) -> Void

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var onTap: (Coordinate) -> Void = { _ in }
        private var area: GeoBounds?
        private var outline: MKPolygon?
        private var picture: Picture?
        private var pictureOverlay: PictureOverlay?
        private var markers: [Marker] = []
        #if os(macOS)
            private var pendingClick: Task<Void, Never>?
        #endif

        func makeMap() -> MapView {
            let map = MapView()
            map.delegate = self
            map.preferredConfiguration = MKStandardMapConfiguration(
                elevationStyle: .flat,
                emphasisStyle: .muted
            )
            map.isPitchEnabled = false
            map.showsScale = true
            let tap = TapRecognizer(target: self, action: #selector(tapped))
            #if os(iOS)
                // Let a double tap zoom in without also moving the area. MapKit's own recognizer is out of reach, so
                // this one does nothing but keep the single tap waiting.
                let doubleTap = UITapGestureRecognizer()
                doubleTap.numberOfTapsRequired = 2
                doubleTap.cancelsTouchesInView = false
                doubleTap.delegate = self
                map.addGestureRecognizer(doubleTap)
                tap.require(toFail: doubleTap)
            #endif
            map.addGestureRecognizer(tap)
            return map
        }

        @objc private func tapped(_ recognizer: TapRecognizer) {
            guard let map = recognizer.view as? MapView else { return }
            #if os(macOS)
                pendingClick?.cancel()
                guard NSApp.currentEvent?.clickCount ?? 1 == 1 else { return }
            #endif
            // Selecting a marker must not move the area.
            guard !map.hasMarker(at: recognizer.location(in: map)) else { return }
            let point = map.convert(recognizer.location(in: map), toCoordinateFrom: map)
            let coordinate = Coordinate(latitude: point.latitude, longitude: point.longitude)
            guard coordinate.isValid else { return }
            #if os(macOS)
                // A double click zooms, so wait for a possible second click before moving the area.
                pendingClick = Task {
                    try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                    if !Task.isCancelled { onTap(coordinate) }
                }
            #else
                onTap(coordinate)
            #endif
        }

        func update(_ map: MapView, with content: TerrainMap) {
            onTap = content.onTap
            if content.area != area {
                let isFirst = area == nil
                area = content.area
                if let outline { map.removeOverlay(outline) }
                outline = area.map { area in
                    let rect = MKMapRect(area)
                    let corners = [
                        MKMapPoint(x: rect.minX, y: rect.minY), MKMapPoint(x: rect.maxX, y: rect.minY),
                        MKMapPoint(x: rect.maxX, y: rect.maxY), MKMapPoint(x: rect.minX, y: rect.maxY),
                    ]
                    return MKPolygon(points: corners, count: corners.count)
                }
                if let outline { map.addOverlay(outline, level: .aboveLabels) }
                if let area {
                    map.show(MKMapRect(area), always: isFirst)
                }
            }
            if content.picture != picture {
                picture = content.picture
                if let pictureOverlay { map.removeOverlay(pictureOverlay) }
                pictureOverlay = picture.map(PictureOverlay.init)
                if let pictureOverlay { map.addOverlay(pictureOverlay, level: .aboveRoads) }
                map.redrawOverlays()
            }
            if content.markers != markers {
                markers = content.markers
                map.removeAnnotations(map.annotations)
                map.addAnnotations(markers.map(MarkerAnnotation.init))
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let picture = overlay as? PictureOverlay { return PictureRenderer(picture) }
            let renderer = MKPolygonRenderer(overlay: overlay)
            renderer.strokeColor = .systemBlue
            renderer.lineWidth = 2
            renderer.lineDashPattern = [6, 5]
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            guard let annotation = annotation as? MarkerAnnotation else { return nil }
            let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
            view.glyphText = annotation.marker.label
            view.markerTintColor = annotation.marker.label == nil ? .systemRed : .systemIndigo
            view.displayPriority = .required
            view.animatesWhenAdded = true
            return view
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
}

final class MapView: MKMapView {
    private var pendingRect: MKMapRect?
    private var isReady: Bool { window != nil && !bounds.isEmpty }

    /// Moves the map to an area, with some space around it.
    ///
    /// - Parameter always: If false, only moves when the area doesn't fit, so that the map stays put under a finger.
    func show(_ rect: MKMapRect, always: Bool) {
        // A map without a size can't work out how far to zoom.
        guard isReady else {
            pendingRect = rect
            return
        }
        guard always || !visibleMapRect.contains(rect) else { return }
        let margin = rect.insetBy(dx: -rect.width * 0.1, dy: -rect.height * 0.1)
        setVisibleMapRect(margin, animated: !always)
    }

    func hasMarker(at point: CGPoint) -> Bool {
        annotations(in: visibleMapRect).contains { annotation in
            guard let annotation = annotation as? any MKAnnotation, let marker = view(for: annotation) else {
                return false
            }
            // A few points more, because that is what the system accepts as well.
            return marker.convert(marker.bounds, to: self).insetBy(dx: -6, dy: -6).contains(point)
        }
    }

    /// MapKit doesn't draw custom overlays by itself if the map was moved around the time it appeared, or was
    /// hidden when they were added.
    func redrawOverlays() {
        for overlay in overlays { renderer(for: overlay)?.setNeedsDisplay() }
    }

    private func showPendingRect() {
        guard isReady, let rect = pendingRect else { return }
        pendingRect = nil
        show(rect, always: true)
    }

    #if os(macOS)
        override func layout() {
            super.layout()
            showPendingRect()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            showPendingRect()
            if window != nil { redrawOverlays() }
        }
    #else
        override func layoutSubviews() {
            super.layoutSubviews()
            showPendingRect()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            showPendingRect()
            if window != nil { redrawOverlays() }
        }
    #endif
}

#if os(iOS)
    extension TerrainMap.Coordinator: UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
#endif

#if os(macOS)
    typealias TapRecognizer = NSClickGestureRecognizer

    extension TerrainMap: NSViewRepresentable {
        func makeNSView(context: Context) -> MapView { context.coordinator.makeMap() }
        func updateNSView(_ map: MapView, context: Context) { context.coordinator.update(map, with: self) }
    }
#else
    typealias TapRecognizer = UITapGestureRecognizer

    extension TerrainMap: UIViewRepresentable {
        func makeUIView(context: Context) -> MapView { context.coordinator.makeMap() }
        func updateUIView(_ map: MapView, context: Context) { context.coordinator.update(map, with: self) }
    }
#endif

private final class MarkerAnnotation: NSObject, MKAnnotation {
    let marker: TerrainMap.Marker
    nonisolated let coordinate: CLLocationCoordinate2D
    nonisolated let title: String?

    init(_ marker: TerrainMap.Marker) {
        self.marker = marker
        coordinate = CLLocationCoordinate2D(marker.coordinate)
        title = marker.title
    }
}

private nonisolated final class PictureOverlay: NSObject, MKOverlay {
    let image: CGImage
    let boundingMapRect: MKMapRect
    var coordinate: CLLocationCoordinate2D {
        MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate
    }

    init(_ picture: TerrainMap.Picture) {
        image = picture.image
        boundingMapRect = MKMapRect(picture.bounds)
    }
}

/// Draws an image that already has the map's projection.
private nonisolated final class PictureRenderer: MKOverlayRenderer {
    private let image: CGImage

    init(_ overlay: PictureOverlay) {
        image = overlay.image
        super.init(overlay: overlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let rect = rect(for: overlay.boundingMapRect)
        context.clip(to: self.rect(for: mapRect))
        context.interpolationQuality = .none
        // Core Graphics draws images from the bottom up.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    }
}

extension CLLocationCoordinate2D {
    nonisolated init(_ coordinate: Coordinate) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}

extension MKMapRect {
    /// The area on the map. Continues past the edge of the map if the area crosses the 180th meridian.
    nonisolated init(_ bounds: GeoBounds) {
        let northwest = MKMapPoint(CLLocationCoordinate2D(latitude: bounds.north, longitude: bounds.west))
        let southwest = MKMapPoint(CLLocationCoordinate2D(latitude: bounds.south, longitude: bounds.west))
        self.init(
            x: northwest.x,
            y: northwest.y,
            width: (bounds.east - bounds.west) / 360 * MKMapSize.world.width,
            height: southwest.y - northwest.y
        )
    }
}
