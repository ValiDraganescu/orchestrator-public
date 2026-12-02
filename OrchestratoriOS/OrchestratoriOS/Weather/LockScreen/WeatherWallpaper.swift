import SwiftUI
import UIKit

/// A Lock Screen wallpaper of the weather now: the painted scene for the
/// place's season, light and sky (clouds, rain, snow, fog drawn in), the
/// temperature under the clock, and a deep "stage" at the bottom where
/// notifications and the red-warning Live Activity sit: the activity's
/// background is the stage colour, so it reads as part of the picture.
///
/// Layout follows the iOS Lock Screen: the clock and its widget row take
/// the top third, so the weather starts at ~36 % of the height; the bottom
/// ~42 % is left to the stage.
struct WeatherWallpaperView: View {
    let place: WeatherPlace
    let forecast: WeatherForecast
    let units: WeatherUnits
    /// A red warning is on: the stage warms towards red.
    let severe: Bool
    let now: Date
    /// The Home Screen version: the painted weather only, no text, no stage.
    var pictureOnly = false

    var body: some View {
        let context = SceneContext(forecast: forecast, latitude: place.latitude, now: now)
        let stage = LockScreenStage.rgb(context, severe: severe)
        let stageColor = Color(red: stage[0], green: stage[1], blue: stage[2])
        GeometryReader { geo in
            ZStack(alignment: .top) {
                WeatherSceneView(context: context, animated: false, fullScreen: false, framing: .classic)
                if let particle = PrecipitationLayer.Particle(context.kind) {
                    PrecipitationLayer(particle: particle)
                }
                if !pictureOnly { lockScreenLayers(context, stageColor: stageColor, width: geo.size.width, height: geo.size.height) }
            }
        }
        .environment(\.weatherSceneMotion, .phone)
    }

    @ViewBuilder
    private func lockScreenLayers(_ context: SceneContext, stageColor: Color, width: CGFloat, height: CGFloat) -> some View {
                LinearGradient(stops: [.init(color: .clear, location: 0.5),
                                       .init(color: stageColor.opacity(0.55), location: 0.62),
                                       .init(color: stageColor.opacity(0.9), location: 0.76),
                                       .init(color: stageColor, location: 0.9)],
                               startPoint: .top, endPoint: .bottom)
                if severe {
                    RadialGradient(colors: [Color.severeRed.opacity(0.28), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.84),
                                   startRadius: 0, endRadius: width * 0.75)
                }
                info(context)
                    .padding(.top, height * 0.355)
                    .frame(width: width)
    }

    private func info(_ context: SceneContext) -> some View {
        let today = forecast.today(at: now)
        return VStack(spacing: 2) {
            HStack(spacing: 5) {
                if place.isCurrentLocation { Image(systemName: "location.fill").font(.footnote) }
                Text(place.name).font(.title3.weight(.semibold))
            }
            Text(units.temperature(forecast.current.temperature))
                .font(.system(size: 92, weight: .thin))
                .padding(.leading, 18)
            Text(forecast.condition.name).font(.title3.weight(.medium))
            if let today {
                Text("Min \(units.temperature(today.low))   Max \(units.temperature(today.high))")
                    .font(.headline)
                    .monospacedDigit()
            }
            hours.padding(.top, 14)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 6, y: 1)
    }

    private var hours: some View {
        HStack(spacing: 0) {
            ForEach(forecast.upcomingHours(from: now, count: 6).dropFirst(), id: \.time) { hour in
                VStack(spacing: 5) {
                    Text(WeatherFormat.hour(hour.time, in: forecast.timeZone))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Image(systemName: hour.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.body)
                        .frame(height: 22)
                    Text(units.temperature(hour.temperature)).font(.callout.weight(.medium))
                }
                .frame(width: 54)
            }
        }
    }
}

/// Renders the wallpaper at the phone's full screen resolution. The size
/// is remembered whenever the app runs (a Shortcut may run it with no
/// window on screen).
@MainActor
enum WeatherWallpaperRenderer {
    private static let sizeKey = "WeatherWallpaperScreen"

    static func rememberScreen(_ screen: UIScreen) {
        UserDefaults.standard.set([screen.bounds.width, screen.bounds.height, screen.scale], forKey: sizeKey)
    }

    private static var screen: (size: CGSize, scale: CGFloat) {
        if let v = UserDefaults.standard.array(forKey: sizeKey) as? [Double], v.count == 3 {
            return (CGSize(width: v[0], height: v[1]), v[2])
        }
        return (CGSize(width: 440, height: 956), 3)
    }

    static func render(place: WeatherPlace, forecast: WeatherForecast, units: WeatherUnits,
                       severe: Bool, pictureOnly: Bool = false, now: Date = Date()) -> UIImage? {
        let (size, scale) = screen
        if !pictureOnly {
            LockScreenStage.remember(SceneContext(forecast: forecast, latitude: place.latitude, now: now))
        }
        let view = WeatherWallpaperView(place: place, forecast: forecast, units: units, severe: severe, now: now,
                                        pictureOnly: pictureOnly)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.isOpaque = true
        return renderer.uiImage
    }

    /// Everything the wallpaper needs, fresh: the place's forecast (if over
    /// 15 minutes old) and every page's warnings, which also brings the
    /// red-warning Live Activity up to date (and may start it). The
    /// picture-only (Home Screen) version skips the warnings: the shortcut
    /// makes it right after the Lock Screen one.
    static func make(placeID: String?, pictureOnly: Bool = false) async throws -> UIImage {
        guard var snapshot = WeatherSnapshot.load(),
              let place = snapshot.places.first(where: { $0.id == placeID }) ?? snapshot.places.first
        else { throw WallpaperError.noPlaces }
        var forecast = snapshot.forecasts[place.id]
        if forecast.map({ Date().timeIntervalSince($0.fetchedAt) > 15 * 60 }) ?? true,
           let fresh = try? await WeatherClient.forecast(latitude: place.latitude, longitude: place.longitude) {
            forecast = fresh
            snapshot.forecasts[place.id] = fresh
            snapshot.save()
        }
        guard let forecast else { throw WallpaperError.noForecast }
        var severe = false
        if !pictureOnly {
            let alerts = await WeatherNotifier.refreshAlerts(for: snapshot.places)
            await SevereWeatherLiveActivity.sync(alerts: alerts, mayStart: true)
            severe = !SevereWeatherLiveActivity.candidates(places: snapshot.places, alerts: alerts).isEmpty
        }
        guard let image = render(place: place, forecast: forecast, units: WeatherUnits(fahrenheit: snapshot.fahrenheit),
                                 severe: severe, pictureOnly: pictureOnly)
        else { throw WallpaperError.render }
        return image
    }

    enum WallpaperError: Error, CustomLocalizedStringResourceConvertible {
        case noPlaces, noForecast, render

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .noPlaces: "Open the Weather tab in Orchestrator once to set up your places."
            case .noForecast: "No forecast yet: check the connection and try again."
            case .render: "Couldn't draw the wallpaper."
            }
        }
    }
}
