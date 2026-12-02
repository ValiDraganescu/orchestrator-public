import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// The modules under the 10-day forecast, in the stock app's order:
/// air quality across the top, then pairs of square tiles, wind wide.
public struct WeatherTilesSection: View {
    public let forecast: WeatherForecast
    public var normals: ClimateNormals?
    public let units: WeatherUnits
    public let now: Date

    public init(forecast: WeatherForecast, normals: ClimateNormals? = nil, units: WeatherUnits, now: Date) {
        self.forecast = forecast
        self.normals = normals
        self.units = units
        self.now = now
    }

    @Environment(\.openWeatherDetail) private var openDetail

    public var body: some View {
        VStack(spacing: 12) {
            if let air = forecast.airQuality { AirQualityTile(air: air) }
            if let normals {
                opens(.conditions, AveragesCard(forecast: forecast, normals: normals, units: units, now: now))
            }
            pair(opens(.feelsLike, FeelsLikeTile(forecast: forecast, units: units)),
                 opens(.uvIndex, UVIndexTile(forecast: forecast, now: now)))
            opens(.wind, WindTile(current: forecast.current, units: units))
            pair(SunTile(forecast: forecast, now: now),
                 opens(.precipitation, PrecipitationTile(forecast: forecast, units: units, now: now)))
            pair(opens(.visibility, VisibilityTile(current: forecast.current, units: units)),
                 opens(.humidity, HumidityTile(current: forecast.current, units: units)))
            MoonCard(now: now)
            pair(opens(.pressure, PressureTile(forecast: forecast, units: units, now: now)),
                 DaylightTile(forecast: forecast, now: now))
        }
    }

    private func pair<A: View, B: View>(_ a: A, _ b: B) -> some View {
        HStack(spacing: 12) { a; b }
    }

    /// Tapping the tile opens today's details on its chart.
    private func opens<V: View>(_ metric: WeatherMetric, _ tile: V) -> some View {
        Button { openDetail(WeatherDetailRequest(day: 0, metric: metric)) } label: { tile }
            .buttonStyle(.plain)
    }
}

public struct AirQualityTile: View {
    public let air: AirQuality

    public var body: some View {
        WeatherCard(title: "Air Quality", systemImage: "aqi.medium") {
            Text("\(air.index)").scaledFont(.system(size: 34, weight: .medium))
            Text(air.category).scaledFont(.title3.weight(.semibold))
            ScaleBar(colors: [.green, .yellow, .orange, .red, .purple, Color(red: 0.5, green: 0.1, blue: 0.2)],
                     fraction: air.fraction)
                .padding(.vertical, 4)
            Text(footer).scaledFont(.footnote)
        }
    }

    private var footer: String {
        var text = "\(air.scaleName) is \(air.index)."
        if let pm25 = air.pm25 { text += " PM2.5 is \(Int(pm25.rounded())) µg/m³" }
        if let pm10 = air.pm10 { text += air.pm25 == nil ? " PM10 is \(Int(pm10.rounded())) µg/m³." : ", PM10 \(Int(pm10.rounded())) µg/m³." }
        else if air.pm25 != nil { text += "." }
        return text
    }
}

public struct FeelsLikeTile: View {
    public let forecast: WeatherForecast
    public let units: WeatherUnits

    public var body: some View {
        let current = forecast.current
        WeatherTile(title: "Feels Like", systemImage: "thermometer.medium") {
            TileValue(text: units.temperature(current.apparentTemperature))
            Spacer(minLength: 0)
            TileFooter(text: footer(current))
        }
    }

    private func footer(_ current: CurrentConditions) -> String {
        let difference = current.apparentTemperature - current.temperature
        if abs(difference) < 2 { return "Similar to the actual temperature." }
        if difference < 0 { return current.windSpeed > 10 ? "Wind is making it feel colder." : "It feels colder than the actual temperature." }
        return current.humidity > 60 ? "Humidity is making it feel warmer." : "It feels warmer than the actual temperature."
    }
}

public struct UVIndexTile: View {
    public let forecast: WeatherForecast
    public let now: Date

    public var body: some View {
        let uv = forecast.current.uvIndex
        WeatherTile(title: "UV Index", systemImage: "sun.max.fill") {
            TileValue(text: "\(Int(uv.rounded()))")
            Text(Self.category(uv)).scaledFont(.title3.weight(.semibold))
            ScaleBar(colors: [.green, .yellow, .orange, .red, .purple], fraction: min(uv / 11, 1))
                .padding(.vertical, 4)
            Spacer(minLength: 0)
            TileFooter(text: footer)
        }
    }

    public static func category(_ uv: Double) -> String {
        switch uv.rounded() {
        case ..<3: return "Low"
        case ..<6: return "Moderate"
        case ..<8: return "High"
        case ..<11: return "Very High"
        default: return "Extreme"
        }
    }

    /// When sun protection matters for the rest of today.
    private var footer: String {
        let zone = forecast.timeZone
        let endOfToday = forecast.days(from: now).dropFirst().first?.date ?? now.addingTimeInterval(86_400)
        let rest = forecast.hourly.filter { $0.time >= now.addingTimeInterval(-3_600) && $0.time < endOfToday }
        let strong = rest.filter { $0.uvIndex >= 3 }
        guard let first = strong.first, let last = strong.last else { return "Low for the rest of the day." }
        let until = WeatherFormat.time(last.time.addingTimeInterval(3_600), in: zone)
        if first.time <= now { return "Use sun protection until \(until)." }
        return "Use sun protection \(WeatherFormat.time(first.time, in: zone))–\(until)."
    }
}

public struct PrecipitationTile: View {
    public let forecast: WeatherForecast
    public let units: WeatherUnits
    public let now: Date

    public var body: some View {
        WeatherTile(title: "Precipitation", systemImage: "drop.fill") {
            TileValue(text: units.precipitation(forecast.precipitationLast24h(at: now)))
            Text("In last 24h").scaledFont(.title3.weight(.semibold))
            Spacer(minLength: 0)
            TileFooter(text: footer)
        }
    }

    private var footer: String {
        let days = forecast.days(from: now)
        guard let next = days.enumerated().first(where: { $0.element.precipitationSum >= 0.5 }) else {
            return "None expected in next \(days.count) days."
        }
        let amount = units.precipitation(next.element.precipitationSum)
        switch next.offset {
        case 0: return "\(amount) expected today."
        case 1: return "Next expected is \(amount) tomorrow."
        default:
            let day = WeatherFormat.weekday(next.element.date.addingTimeInterval(43_200), in: forecast.timeZone)
            return "Next expected is \(amount) on \(day)."
        }
    }
}

public struct VisibilityTile: View {
    public let current: CurrentConditions
    public let units: WeatherUnits

    public var body: some View {
        WeatherTile(title: "Visibility", systemImage: "eye.fill") {
            TileValue(text: units.visibility(current.visibility))
            Spacer(minLength: 0)
            TileFooter(text: footer)
        }
    }

    private var footer: String {
        switch current.visibility {
        case 20_000...: return "Perfectly clear view."
        case 10_000...: return "Clear view."
        case 4_000...: return "Haze is slightly affecting visibility."
        case 1_000...: return "Haze is affecting visibility."
        default: return "Fog is affecting visibility."
        }
    }
}

public struct HumidityTile: View {
    public let current: CurrentConditions
    public let units: WeatherUnits

    public var body: some View {
        WeatherTile(title: "Humidity", systemImage: "humidity.fill") {
            TileValue(text: "\(Int(current.humidity.rounded()))%")
            Spacer(minLength: 0)
            TileFooter(text: "The dew point is \(units.temperature(current.dewPoint)) right now.")
        }
    }
}

/// Phase, illumination and the next full moon beside a drawn moon.
public struct MoonCard: View {
    public let now: Date

    public var body: some View {
        let moon = MoonPhase(date: now)
        WeatherCard(title: moon.name, systemImage: "moon") {
            HStack(spacing: 14) {
                VStack(spacing: 0) {
                    row("Illumination", "\(Int((moon.illumination * 100).rounded()))%")
                    Rectangle().fill(.white.opacity(0.22)).frame(height: 0.5)
                    row("Moon Age", "\(Int(moon.age.rounded())) days")
                    Rectangle().fill(.white.opacity(0.22)).frame(height: 0.5)
                    row("Next Full Moon", moon.daysUntilFullMoon == 0 ? "Today" : "\(moon.daysUntilFullMoon) days")
                }
                MoonDisc(phase: moon).frame(width: 104, height: 104)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.white.opacity(0.8))
            Spacer()
            Text(value)
        }
        .scaledFont(.footnote)
        .padding(.vertical, 10)
    }
}

/// A grey moon with a few maria, the unlit part shaded for the phase.
private struct MoonDisc: View {
    public let phase: MoonPhase

    public var body: some View {
        Canvas { gc, size in
            let r = min(size.width, size.height) / 2 - 12
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let disc = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            gc.drawLayer { glow in
                glow.addFilter(.blur(radius: 10))
                glow.fill(disc, with: .color(.white.opacity(0.35)))
            }
            gc.fill(disc, with: .radialGradient(Gradient(colors: [Color(white: 0.92), Color(white: 0.68)]),
                                                center: CGPoint(x: c.x - r * 0.3, y: c.y - r * 0.3),
                                                startRadius: 0, endRadius: r * 1.4))
            var maria = gc
            maria.clip(to: disc)
            for (dx, dy, mr) in [(-0.3, -0.25, 0.28), (0.15, -0.35, 0.18), (0.25, 0.05, 0.25), (-0.15, 0.3, 0.2),
                                 (0.4, 0.4, 0.12), (-0.5, 0.15, 0.1), (0.05, 0.55, 0.08)] {
                let rect = CGRect(x: c.x + r * (dx - mr), y: c.y + r * (dy - mr), width: r * mr * 2, height: r * mr * 1.8)
                maria.fill(Path(ellipseIn: rect), with: .color(Color(white: 0.45).opacity(0.35)))
            }
            // The lit part: the limb on the lit side (right while waxing,
            // left while waning) closed by the terminator, a half-ellipse
            // whose width follows the illumination. The shadow is the disc
            // minus that, filled even-odd.
            let side: CGFloat = phase.age < MoonPhase.synodicMonth / 2 ? 1 : -1
            let e = r * CGFloat(1 - 2 * phase.illumination)
            var lit = Path()
            lit.move(to: CGPoint(x: c.x, y: c.y - r))
            for step in 0...40 {
                let a = -Double.pi / 2 + Double.pi * Double(step) / 40      // top → bottom along the limb
                lit.addLine(to: CGPoint(x: c.x + side * r * CGFloat(cos(a)), y: c.y + r * CGFloat(sin(a))))
            }
            for step in 0...40 {
                let a = Double.pi / 2 - Double.pi * Double(step) / 40       // bottom → top along the terminator
                lit.addLine(to: CGPoint(x: c.x + side * e * CGFloat(cos(a)), y: c.y + r * CGFloat(sin(a))))
            }
            lit.closeSubpath()
            var shadow = disc
            shadow.addPath(lit)
            gc.fill(shadow, with: .color(.black.opacity(0.68)), style: FillStyle(eoFill: true))
        }
    }
}

/// How long the sun is up today and how that compares with yesterday.
public struct DaylightTile: View {
    public let forecast: WeatherForecast
    public let now: Date

    public var body: some View {
        WeatherTile(title: "Daylight", systemImage: "sun.horizon") {
            TileValue(text: length(today).map(Self.format) ?? "—")
            Text("Today").scaledFont(.title3.weight(.semibold))
            Spacer(minLength: 0)
            TileFooter(text: footer)
        }
    }

    private var today: DayForecast? { forecast.today(at: now) }

    private var yesterday: DayForecast? {
        guard let today, let index = forecast.daily.firstIndex(of: today), index > 0 else { return nil }
        return forecast.daily[index - 1]
    }

    private func length(_ day: DayForecast?) -> TimeInterval? {
        guard let rise = day?.sunrise, let set = day?.sunset else { return nil }
        return set.timeIntervalSince(rise)
    }

    private var footer: String {
        guard let now = length(today), let before = length(yesterday) else { return "" }
        let minutes = Int(((now - before) / 60).rounded())
        if minutes == 0 { return "About the same as yesterday." }
        return "\(abs(minutes)) min \(minutes > 0 ? "longer" : "shorter") than yesterday."
    }

    public static func format(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return "\(minutes / 60)h \(minutes % 60)m"
    }
}
