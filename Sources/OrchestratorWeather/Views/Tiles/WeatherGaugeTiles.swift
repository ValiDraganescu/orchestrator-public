import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// Wind: speed, gusts and direction on the left, a compass on the right.
public struct WindTile: View {
    public let current: CurrentConditions
    public let units: WeatherUnits

    public var body: some View {
        WeatherCard(title: "Wind", systemImage: "wind") {
            HStack(spacing: 16) {
                VStack(spacing: 0) {
                    row("Wind", units.wind(current.windSpeed))
                    divider
                    row("Gusts", units.wind(current.windGusts))
                    divider
                    row("Direction", "\(Int(current.windDirection.rounded()))° \(WeatherFormat.compassPoint(current.windDirection))")
                }
                Compass(direction: current.windDirection, speed: units.windSpeed(current.windSpeed), unit: units.windUnit)
                    .frame(width: 124, height: 124)
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.22)).frame(height: 0.5)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.white.opacity(0.6))
        }
        .scaledFont(.subheadline)
        .padding(.vertical, 9)
    }
}

private struct Compass: View {
    public let direction: Double
    public let speed: String
    public let unit: String

    public var body: some View {
        ZStack {
            Canvas { gc, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) / 2
                for i in 0..<120 {
                    let angle = Double(i) * 3 * .pi / 180
                    let long = i % 10 == 0
                    let inner = radius - (long ? 8 : 5)
                    var tick = Path()
                    tick.move(to: point(center, radius, angle))
                    tick.addLine(to: point(center, inner, angle))
                    gc.stroke(tick, with: .color(.white.opacity(long ? 0.7 : 0.3)), lineWidth: 1)
                }
            }
            ForEach(Array(["N", "E", "S", "W"].enumerated()), id: \.offset) { index, letter in
                Text(letter)
                    .scaledFont(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .offset(y: -46)
                    .rotationEffect(.degrees(Double(index) * 90))
            }
            // The arrow points where the wind blows to.
            Arrow()
                .fill(.white)
                .frame(width: 10, height: 104)
                .rotationEffect(.degrees(direction + 180))
            Circle()
                .fill(.ultraThinMaterial)
                .frame(width: 52, height: 52)
            VStack(spacing: -2) {
                Text(speed).scaledFont(.title3.weight(.semibold))
                Text(unit).scaledFont(.caption2.weight(.semibold))
            }
        }
    }

    private func point(_ center: CGPoint, _ radius: CGFloat, _ angle: Double) -> CGPoint {
        CGPoint(x: center.x + radius * CGFloat(sin(angle)), y: center.y - radius * CGFloat(cos(angle)))
    }

    private struct Arrow: Shape {
        public func path(in rect: CGRect) -> Path {
            var path = Path()
            let mid = rect.midX
            path.move(to: CGPoint(x: mid, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 12))
            path.addLine(to: CGPoint(x: mid + 1.2, y: rect.minY + 10))
            path.addLine(to: CGPoint(x: mid + 1.2, y: rect.maxY - 6))
            path.addEllipse(in: CGRect(x: mid - 4, y: rect.maxY - 8, width: 8, height: 8))
            path.move(to: CGPoint(x: mid - 1.2, y: rect.maxY - 6))
            path.addLine(to: CGPoint(x: mid - 1.2, y: rect.minY + 10))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 12))
            path.closeSubpath()
            return path
        }
    }
}

/// Next sun event big, the day's sun path with the sun on it, the other
/// event under it.
public struct SunTile: View {
    public let forecast: WeatherForecast
    public let now: Date

    public var body: some View {
        let zone = forecast.timeZone
        let days = forecast.days(from: now)
        let today = days.first
        let tomorrow = days.dropFirst().first
        if let polar = today?.polarSun {
            WeatherTile(title: polar == .alwaysUp ? "Midnight Sun" : "Polar Night",
                        systemImage: polar == .alwaysUp ? "sun.max.fill" : "moon.stars.fill") {
                TileValue(text: polar == .alwaysUp ? "All day" : "No sun")
                Spacer(minLength: 0)
                TileFooter(text: polar == .alwaysUp ? "The sun doesn't set today." : "The sun doesn't rise today.")
            }
        } else {
            sunTile(today: today, tomorrow: tomorrow, zone: zone)
        }
    }

    private func sunTile(today: DayForecast?, tomorrow: DayForecast?, zone: TimeZone) -> some View {
        let event = nextEvent(today: today, tomorrow: tomorrow)
        return WeatherTile(title: event.isSunrise ? "Sunrise" : "Sunset",
                    systemImage: event.isSunrise ? "sunrise.fill" : "sunset.fill") {
            TileValue(text: event.time.map { WeatherFormat.time($0, in: zone) } ?? "—")
            SunPath(sunrise: today?.sunrise, sunset: today?.sunset, dayStart: today?.date, now: now)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
            Spacer(minLength: 0)
            TileFooter(text: event.other.map { "\(event.isSunrise ? "Sunset" : "Sunrise"): \(WeatherFormat.time($0, in: zone))" } ?? "")
        }
    }

    private func nextEvent(today: DayForecast?, tomorrow: DayForecast?) -> (isSunrise: Bool, time: Date?, other: Date?) {
        if let rise = today?.actualSunrise, now < rise { return (true, rise, today?.actualSunset) }
        if let set = today?.actualSunset, now < set { return (false, set, tomorrow?.actualSunrise) }
        return (true, tomorrow?.actualSunrise, tomorrow?.actualSunset)
    }
}

private struct SunPath: View {
    public let sunrise: Date?
    public let sunset: Date?
    public let dayStart: Date?
    public let now: Date

    public var body: some View {
        Canvas { gc, size in
            guard let sunrise, let sunset, let dayStart else { return }
            let day: Double = 86_400
            let rise = sunrise.timeIntervalSince(dayStart) / day
            let set = sunset.timeIntervalSince(dayStart) / day
            let noon = (rise + set) / 2
            let horizonOffset = cos(2 * .pi * (rise - noon))
            // Elevation-like curve: positive between sunrise and sunset.
            func height(_ x: Double) -> Double { cos(2 * .pi * (x - noon)) - horizonOffset }
            let top = 1 - horizonOffset, bottom = -1 - horizonOffset
            func y(_ x: Double) -> CGFloat {
                CGFloat((top - height(x)) / (top - bottom)) * size.height
            }
            let horizon = y(rise)
            var curve = Path()
            for step in 0...100 {
                let x = Double(step) / 100
                let p = CGPoint(x: CGFloat(x) * size.width, y: y(x))
                step == 0 ? curve.move(to: p) : curve.addLine(to: p)
            }
            gc.stroke(curve, with: .color(.white.opacity(0.35)), lineWidth: 2)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: horizon))
            line.addLine(to: CGPoint(x: size.width, y: horizon))
            gc.stroke(line, with: .color(.white.opacity(0.4)), lineWidth: 1)
            let nowX = min(max(now.timeIntervalSince(dayStart) / day, 0), 1)
            let sun = CGPoint(x: CGFloat(nowX) * size.width, y: y(nowX))
            gc.fill(Path(ellipseIn: CGRect(x: sun.x - 5, y: sun.y - 5, width: 10, height: 10)),
                    with: .color(height(nowX) >= 0 ? .white : .white.opacity(0.4)))
        }
    }
}

/// Pressure: a gauge from 960 to 1060 hPa with a needle and the trend.
public struct PressureTile: View {
    public let forecast: WeatherForecast
    public let units: WeatherUnits
    public let now: Date

    public var body: some View {
        let pressure = forecast.current.pressure
        WeatherTile(title: "Pressure", systemImage: "gauge.with.dots.needle.33percent") {
            ZStack {
                Gauge(fraction: (pressure - 960) / 100)
                VStack(spacing: 0) {
                    Image(systemName: trend.symbol).scaledFont(.caption.weight(.bold))
                    Text(units.pressureValue(pressure)).scaledFont(.title3.weight(.semibold))
                    Text(units.pressureUnit).scaledFont(.caption2).foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(trend.label).scaledFont(.footnote).frame(maxWidth: .infinity)
        }
    }

    /// Next three hours against now.
    private var trend: (symbol: String, label: String) {
        guard let index = forecast.hourIndex(at: now),
              let current = forecast.hourly[index].pressure,
              index + 3 < forecast.hourly.count,
              let later = forecast.hourly[index + 3].pressure else { return ("equal", "Steady") }
        if later - current > 0.6 { return ("arrow.up", "Rising") }
        if current - later > 0.6 { return ("arrow.down", "Falling") }
        return ("equal", "Steady")
    }

    private struct Gauge: View {
        public let fraction: Double

        public var body: some View {
            Canvas { gc, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius: CGFloat = min(size.width, size.height) / 2 - 2
                let start = 135.0, sweep = 270.0
                func polar(_ degrees: Double, _ r: CGFloat) -> CGPoint {
                    let radians = degrees * Double.pi / 180
                    return CGPoint(x: center.x + r * CGFloat(cos(radians)), y: center.y + r * CGFloat(sin(radians)))
                }
                for i in 0...54 {
                    let degrees = start + sweep * Double(i) / 54
                    var tick = Path()
                    tick.move(to: polar(degrees, radius))
                    tick.addLine(to: polar(degrees, radius - 8))
                    gc.stroke(tick, with: .color(.white.opacity(0.35)), lineWidth: 1)
                }
                let degrees = start + sweep * min(max(fraction, 0), 1)
                var needle = Path()
                needle.move(to: polar(degrees, radius + 1))
                needle.addLine(to: polar(degrees, radius - 12))
                gc.stroke(needle, with: .color(.white), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
        }
    }
}
