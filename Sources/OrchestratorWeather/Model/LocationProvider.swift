import CoreLocation
import MapKit

/// Where the device is, for the My Location page.
public enum WeatherLocationFix: Equatable {
    case located(CLLocation)
    /// The user refused (or a policy restricts) location access.
    case denied
    /// Allowed, but no fix came (indoors, timed out).
    case unavailable
}

/// One-shot "where am I" for the My Location page. Asks for When In Use
/// the first time; city-level accuracy is plenty for a forecast.
@MainActor
public final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []
    private var locationWaiters: [CheckedContinuation<CLLocation?, Never>] = []

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    public var isDenied: Bool {
        manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted
    }

    private var isAuthorized: Bool {
        #if os(iOS)
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
        #else
        // The Mac reports a "when in use" grant as `.authorizedAlways`.
        manager.authorizationStatus == .authorizedAlways
        #endif
    }

    public func fix() async -> WeatherLocationFix {
        if let location = await currentLocation() { return .located(location) }
        return isDenied ? .denied : .unavailable
    }

    public func currentLocation() async -> CLLocation? {
        #if DEBUG
        // `-WeatherLocation lat,lon` (Simulator): a fixed spot, no permission prompt.
        if let fixed = UserDefaults.standard.string(forKey: "WeatherLocation")?.split(separator: ","),
           fixed.count == 2, let lat = Double(fixed[0]), let lon = Double(fixed[1]) {
            return CLLocation(latitude: lat, longitude: lon)
        }
        #endif
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { continuation in
                authorizationWaiters.append(continuation)
                guard authorizationWaiters.count == 1 else { return }
                manager.requestWhenInUseAuthorization()
                // No answer comes while the prompt waits for the user, nor
                // ever when Location Services are off for the whole Mac:
                // give up for this refresh (the next one asks again).
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(30))
                    self?.authorizationAnswered()
                }
            }
        }
        guard isAuthorized else { return nil }
        if let recent = manager.location, -recent.timestamp.timeIntervalSinceNow < 300 {
            return recent
        }
        return await withCheckedContinuation { continuation in
            locationWaiters.append(continuation)
            guard locationWaiters.count == 1 else { return }
            manager.requestLocation()
            // requestLocation can take a while indoors; never hang the refresh.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                self?.finish(with: self?.manager.location)
            }
        }
    }

    private func finish(with location: CLLocation?) {
        let waiters = locationWaiters
        locationWaiters = []
        waiters.forEach { $0.resume(returning: location) }
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard manager.authorizationStatus != .notDetermined else { return }
            authorizationAnswered()
        }
    }

    private func authorizationAnswered() {
        let waiters = authorizationWaiters
        authorizationWaiters = []
        waiters.forEach { $0.resume() }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { finish(with: locations.last) }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(with: manager.location) }
    }
}

/// The city name for a coordinate (the My Location page's title).
public enum LocationNamer {
    public static func name(for location: CLLocation) async -> String? {
        guard let request = MKReverseGeocodingRequest(location: location),
              let item = try? await request.mapItems.first else { return nil }
        return item.addressRepresentations?.cityName ?? item.name
    }
}
