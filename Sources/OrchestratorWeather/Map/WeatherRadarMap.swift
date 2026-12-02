import MapKit
import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// A saved place on the weather map: a bubble with its temperature.
public struct WeatherMapPin: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let coordinate: CLLocationCoordinate2D
    public let temperature: String?
    public let isCurrentLocation: Bool

    public init(id: String, name: String, coordinate: CLLocationCoordinate2D, temperature: String?, isCurrentLocation: Bool) {
        self.id = id
        self.name = name
        self.coordinate = coordinate
        self.temperature = temperature
        self.isCurrentLocation = isCurrentLocation
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.temperature == b.temperature
            && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }
}

/// MKMapView with one weather frame on top (SwiftUI's `Map` can't draw
/// tile overlays). Changing `frame` puts the new frame over the old one
/// and drops the old one once the new tiles are in, so playback doesn't
/// flash empty.
public struct WeatherRadarMap {
    public let center: CLLocationCoordinate2D
    /// Visible height of the region, in metres.
    public var span: CLLocationDistance = 600_000
    public let frame: WeatherMapFrame?
    public let opacity: Double
    public var pins: [WeatherMapPin] = []
    public var interactive = true
    /// Bump to fly back to `center`.
    public var recenter = 0

    public init(center: CLLocationCoordinate2D, span: CLLocationDistance = 600_000, frame: WeatherMapFrame?,
                opacity: Double, pins: [WeatherMapPin] = [], interactive: Bool = true, recenter: Int = 0) {
        self.center = center
        self.span = span
        self.frame = frame
        self.opacity = opacity
        self.pins = pins
        self.interactive = interactive
        self.recenter = recenter
    }

    func makeMap(_ coordinator: Coordinator) -> MKMapView {
        let map = MKMapView()
        map.delegate = coordinator
        #if canImport(UIKit)
        map.overrideUserInterfaceStyle = .dark
        map.isUserInteractionEnabled = interactive
        #else
        map.appearance = NSAppearance(named: .darkAqua)
        map.isZoomEnabled = interactive
        map.isScrollEnabled = interactive
        #endif
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.showsScale = false
        // Radar is only sharp to about city level; past that it's blur.
        map.cameraZoomRange = MKMapView.CameraZoomRange(minCenterCoordinateDistance: 40_000)
        map.register(PinView.self, forAnnotationViewWithReuseIdentifier: PinView.reuseID)
        map.setRegion(MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span), animated: false)
        coordinator.recenter = recenter
        return map
    }

    func update(_ map: MKMapView, _ coordinator: Coordinator) {
        coordinator.opacity = opacity
        if coordinator.recenter != recenter {
            coordinator.recenter = recenter
            map.setRegion(MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span), animated: true)
        }
        coordinator.show(frame, on: map)
        coordinator.update(pins, on: map)
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public final class Coordinator: NSObject, MKMapViewDelegate {
        public var opacity = 0.8
        public var recenter = 0
        private var shownPins: [WeatherMapPin] = []

        public func show(_ frame: WeatherMapFrame?, on map: MKMapView) {
            let overlays = map.overlays.compactMap { $0 as? WeatherTileOverlay }
            if overlays.last?.frame == frame {
                overlays.forEach { (map.renderer(for: $0) as? MKTileOverlayRenderer)?.alpha = opacity }
                return
            }
            guard let frame else { map.removeOverlays(overlays); return }
            let next = WeatherTileOverlay(frame: frame)
            // Keep only what's on screen under the new frame; drop it
            // when the new frame's tiles are in (or after a second).
            let settled = overlays.filter { $0.isSettledOnScreen }
            map.removeOverlays(overlays.filter { !$0.isSettledOnScreen })
            let below = settled.last
            map.removeOverlays(settled.dropLast())
            var done = false
            let finish = { [weak map, weak next] in
                // A frame already replaced by a newer one leaves the map alone.
                guard !done, let map, let next, map.overlays.contains(where: { $0 === next }) else { return }
                done = true
                next.isSettledOnScreen = true
                if let below { map.removeOverlay(below) }
            }
            next.onSettled = finish
            map.addOverlay(next, level: .aboveRoads)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: finish)
        }

        public func update(_ pins: [WeatherMapPin], on map: MKMapView) {
            guard pins != shownPins else { return }
            shownPins = pins
            map.removeAnnotations(map.annotations.filter { $0 is PinAnnotation })
            map.addAnnotations(pins.map(PinAnnotation.init))
        }

        public func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let tiles = overlay as? MKTileOverlay else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKTileOverlayRenderer(tileOverlay: tiles)
            renderer.alpha = opacity
            return renderer
        }

        public func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let pin = annotation as? PinAnnotation else { return nil }
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: PinView.reuseID, for: pin) as? PinView
            view?.configure(pin.pin)
            return view
        }
    }
}

#if canImport(UIKit)
extension WeatherRadarMap: UIViewRepresentable {
    public func makeUIView(context: Context) -> MKMapView { makeMap(context.coordinator) }
    public func updateUIView(_ map: MKMapView, context: Context) { update(map, context.coordinator) }
}
#else
extension WeatherRadarMap: NSViewRepresentable {
    public func makeNSView(context: Context) -> MKMapView { makeMap(context.coordinator) }
    public func updateNSView(_ map: MKMapView, context: Context) { update(map, context.coordinator) }
}
#endif

private final class PinAnnotation: NSObject, MKAnnotation {
    public let pin: WeatherMapPin
    public var coordinate: CLLocationCoordinate2D { pin.coordinate }
    public var title: String? { pin.name }

    public init(_ pin: WeatherMapPin) { self.pin = pin }
}

/// A dark capsule with the temperature (an arrow for My Location),
/// the city name under it.
private final class PinView: MKAnnotationView {
    public static let reuseID = "weather-pin"
    #if canImport(UIKit)
    private let host = UIHostingController(rootView: PinLabel(pin: nil))
    private var label: UIView { host.view }
    #else
    private let host = NSHostingView(rootView: PinLabel(pin: nil))
    private var label: NSView { host }
    #endif

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        #if canImport(UIKit)
        host.view.backgroundColor = .clear
        #endif
        addSubview(label)
        collisionMode = .rectangle
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func configure(_ pin: WeatherMapPin) {
        host.rootView = PinLabel(pin: pin)
        #if canImport(UIKit)
        let size = host.sizeThatFits(in: CGSize(width: 200, height: 80))
        #else
        let size = host.fittingSize
        #endif
        label.frame = CGRect(origin: .zero, size: size)
        frame.size = size
        centerOffset = CGPoint(x: 0, y: -size.height / 2 + 16)
        displayPriority = pin.isCurrentLocation ? .required : .defaultHigh
    }
}

private struct PinLabel: View {
    public let pin: WeatherMapPin?

    public var body: some View {
        if let pin {
            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    if pin.isCurrentLocation {
                        Image(systemName: "location.fill").scaledFont(.system(size: 10, weight: .bold))
                    }
                    Text(pin.temperature ?? "--").scaledFont(.system(size: 15, weight: .semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.7)))
                .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 0.5))
                Text(pin.name)
                    .scaledFont(.system(size: 11, weight: .semibold))
                    .shadow(color: .black.opacity(0.8), radius: 2)
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .fixedSize()
        }
    }
}
