import SwiftUI
import WidgetKit

struct WeatherWidgetView: View {
    let entry: WeatherEntry
    /// Set by the app's debug gallery, which draws the widgets outside WidgetKit.
    var galleryFamily: WidgetFamily?
    @Environment(\.widgetFamily) private var widgetFamily
    private var family: WidgetFamily { galleryFamily ?? widgetFamily }

    var body: some View {
        Group {
            if let place = entry.place, let forecast = entry.forecast {
                switch family {
                case .accessoryInline: inline(place, forecast)
                case .accessoryCircular: circular(forecast)
                case .accessoryRectangular: rectangular(place, forecast)
                case .systemMedium: medium(place, forecast)
                case .systemLarge: large(place, forecast)
                default: small(place, forecast)
                }
            } else {
                Text("Open the Weather tab in Orchestrator once to set up this widget.")
                    .font(.caption)
                    .foregroundStyle(.white)
            }
        }
        .containerBackground(for: .widget) { background }
    }

    /// The gallery's stand-in for the container background.
    var galleryBackground: some View { background }

    // MARK: - Background

    @ViewBuilder
    private var background: some View {
        if family.isAccessory {
            AccessoryWidgetBackground()
        } else if let place = entry.place, let forecast = entry.forecast {
            let context = SceneContext(forecast: forecast, latitude: place.latitude, now: entry.date)
            ZStack {
                if let painting = context.painting() {
                    Image(decorative: painting.image, scale: 1).resizable().scaledToFill()
                } else {
                    Color(red: 0.2, green: 0.35, blue: 0.55)
                }
                LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.05), .black.opacity(0.55)],
                               startPoint: .top, endPoint: .bottom)
            }
        } else {
            Color(red: 0.2, green: 0.35, blue: 0.55)
        }
    }

    // MARK: - Home Screen

    private func header(_ place: WeatherPlace, _ forecast: WeatherForecast, big: CGFloat) -> some View {
        let now = forecast.conditions(at: entry.date)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                Text(place.name).font(.headline).lineLimit(1)
                if place.isCurrentLocation { Image(systemName: "location.fill").font(.caption2) }
            }
            Text(entry.units.temperature(now.temperature))
                .font(.system(size: big, weight: .light))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
    }

    private func conditionBlock(_ forecast: WeatherForecast) -> some View {
        let now = forecast.conditions(at: entry.date)
        let condition = WeatherCondition(code: now.code)
        let today = forecast.today(at: entry.date)
        return VStack(alignment: .leading, spacing: 2) {
            Image(systemName: condition.symbol(isDay: now.isDay))
                .symbolRenderingMode(.multicolor)
                .font(.body)
            Text(condition.name).font(.caption.weight(.semibold)).lineLimit(1)
            if let today {
                Text("Min \(entry.units.temperature(today.low))  Max \(entry.units.temperature(today.high))")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    private func small(_ place: WeatherPlace, _ forecast: WeatherForecast) -> some View {
        VStack(alignment: .leading) {
            header(place, forecast, big: 44)
            Spacer(minLength: 0)
            conditionBlock(forecast)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func medium(_ place: WeatherPlace, _ forecast: WeatherForecast) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                header(place, forecast, big: 40)
                Spacer()
                conditionBlock(forecast).frame(width: 120, alignment: .leading)
            }
            Spacer(minLength: 0)
            hourly(forecast)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
    }

    private func large(_ place: WeatherPlace, _ forecast: WeatherForecast) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                header(place, forecast, big: 44)
                Spacer()
                conditionBlock(forecast).frame(width: 130, alignment: .leading)
            }
            hourly(forecast)
            Divider().overlay(.white.opacity(0.4))
            daily(forecast)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
    }

    private func hourly(_ forecast: WeatherForecast) -> some View {
        let hours = forecast.upcomingHours(from: entry.date, count: 7).dropFirst()
        return HStack(spacing: 0) {
            ForEach(Array(hours), id: \.time) { hour in
                VStack(spacing: 4) {
                    Text(WeatherFormat.hour(hour.time, in: forecast.timeZone))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Image(systemName: hour.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.callout)
                        .frame(height: 20)
                    Text(entry.units.temperature(hour.temperature))
                        .font(.callout.weight(.medium))
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func daily(_ forecast: WeatherForecast) -> some View {
        let days = Array(forecast.days(from: entry.date).dropFirst().prefix(5))
        return VStack(spacing: 6) {
            ForEach(days, id: \.date) { day in
                let noon = day.date.addingTimeInterval(43_200)
                HStack {
                    Text("\(WeatherFormat.dayMonth(noon, in: forecast.timeZone)) \(WeatherFormat.weekday(noon, in: forecast.timeZone))")
                        .font(.subheadline.weight(.medium))
                        .frame(width: 92, alignment: .leading)
                    Image(systemName: day.symbol)
                        .symbolRenderingMode(.multicolor)
                        .frame(width: 28)
                    Spacer()
                    Text("Min \(entry.units.temperature(day.low))").foregroundStyle(.white.opacity(0.75))
                    Text("Max \(entry.units.temperature(day.high))").frame(width: 62, alignment: .trailing)
                }
                .font(.subheadline)
                .monospacedDigit()
            }
        }
    }

    // MARK: - Lock Screen

    private func inline(_ place: WeatherPlace, _ forecast: WeatherForecast) -> some View {
        let now = forecast.conditions(at: entry.date)
        return Label("\(entry.units.temperature(now.temperature)) \(place.name)",
                     systemImage: WeatherCondition(code: now.code).symbol(isDay: now.isDay))
    }

    private func circular(_ forecast: WeatherForecast) -> some View {
        let now = forecast.conditions(at: entry.date)
        let today = forecast.today(at: entry.date)
        let low = today?.low ?? now.temperature, high = max(today?.high ?? now.temperature, low + 1)
        return Gauge(value: min(max(now.temperature, low), high), in: low...high) {
            Image(systemName: WeatherCondition(code: now.code).symbol(isDay: now.isDay))
        } currentValueLabel: {
            Text(entry.units.temperature(now.temperature))
        } minimumValueLabel: {
            Text("\(Int(entry.units.degrees(low).rounded()))")
        } maximumValueLabel: {
            Text("\(Int(entry.units.degrees(high).rounded()))")
        }
        .gaugeStyle(.accessoryCircular)
    }

    private func rectangular(_ place: WeatherPlace, _ forecast: WeatherForecast) -> some View {
        let now = forecast.conditions(at: entry.date)
        let condition = WeatherCondition(code: now.code)
        let today = forecast.today(at: entry.date)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: condition.symbol(isDay: now.isDay))
                Text(place.name).font(.headline).lineLimit(1)
            }
            Text("\(entry.units.temperature(now.temperature)) \(condition.name)").lineLimit(1)
            if let today {
                Text("Min \(entry.units.temperature(today.low))  Max \(entry.units.temperature(today.high))")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension WidgetFamily {
    var isAccessory: Bool {
        self == .accessoryInline || self == .accessoryCircular || self == .accessoryRectangular
    }
}
