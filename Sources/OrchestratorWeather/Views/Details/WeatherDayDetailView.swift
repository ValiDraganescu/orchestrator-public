import Charts
import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

/// What to open the day details on: which day (0 = today) and which chart.
public struct WeatherDetailRequest: Identifiable, Equatable {
    public var day: Int
    public var metric: WeatherMetric

    public init(day: Int, metric: WeatherMetric) {
        self.day = day
        self.metric = metric
    }
    public var id: String { "\(day)-\(metric.rawValue)" }
}

extension EnvironmentValues {
    /// Opens the day details from a tile or a 10-day row.
    @Entry public var openWeatherDetail: (WeatherDetailRequest) -> Void = { _ in }
}

/// The stock app's detail sheet: a day picker across the top, the
/// metric menu as the title, the day's hourly chart, and a summary.
public struct WeatherDayDetailView: View {
    public let forecast: WeatherForecast
    public let normals: ClimateNormals?
    public let units: WeatherUnits

    /// The day shown (0 is today) and the chart; both change in the sheet.
    @State private var day: Int
    @State private var metric: WeatherMetric

    public init(forecast: WeatherForecast, normals: ClimateNormals?, units: WeatherUnits, day: Int, metric: WeatherMetric) {
        self.forecast = forecast
        self.normals = normals
        self.units = units
        _day = State(initialValue: day)
        _metric = State(initialValue: metric)
    }
    @Environment(\.dismiss) private var dismiss

    private var days: [DayForecast] { forecast.days(from: .now) }
    private var zone: TimeZone { forecast.timeZone }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    #if os(macOS)
                    // A Mac sheet has no navigation bar for the menu and Done.
                    ZStack {
                        metricMenu.menuIndicator(.hidden).macPlainButton().fixedSize()
                        HStack {
                            Spacer()
                            Button("Done") { dismiss() }
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(.top, 14)
                    #endif
                    dayStrip
                    if let selected = days[safe: day] {
                        header(selected)
                        chart(selected)
                            .frame(height: 230)
                        if metric == .conditions { chanceChart(selected).frame(height: 90) }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Daily Summary").scaledFont(.headline)
                            Text(summary(selected)).foregroundStyle(.white.opacity(0.85))
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .weatherPanel(cornerRadius: 16)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .background { Color(red: 0.07, green: 0.08, blue: 0.11).ignoresSafeArea() }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .principal) { metricMenu }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            #endif
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
    }

    // MARK: - Pickers

    private var metricMenu: some View {
        Menu {
            Picker("Show", selection: $metric) {
                ForEach(WeatherMetric.allCases) { metric in
                    Label(metric.title, systemImage: metric.systemImage).tag(metric)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: metric.systemImage)
                Text(metric.title).scaledFont(.headline)
                Image(systemName: "chevron.down").scaledFont(.caption.weight(.bold))
            }
            .foregroundStyle(.white)
        }
    }

    private var dayStrip: some View {
        HStack(spacing: 0) {
            ForEach(Array(days.enumerated()), id: \.offset) { index, item in
                let noon = item.date.addingTimeInterval(43_200)
                Button { withAnimation(.snappy) { day = index } } label: {
                    VStack(spacing: 6) {
                        Text(String(WeatherFormat.weekday(noon, in: zone).prefix(1)))
                            .scaledFont(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text(WeatherFormat.dayMonth(noon, in: zone).prefix(2))
                            .scaledFont(.callout.weight(.semibold))
                            .monospacedDigit()
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(index == day ? Color.white : .clear))
                            .foregroundStyle(index == day ? .black : .white)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 6)
    }

    // MARK: - Header and chart

    private func hours(of item: DayForecast) -> [HourForecast] {
        forecast.hourly.filter { $0.time >= item.date && $0.time < item.date.addingTimeInterval(86_400) }
    }

    private func values(_ item: DayForecast) -> [(Date, Double)] {
        hours(of: item).compactMap { hour in metric.value(hour, units: units).map { (hour.time, $0) } }
    }

    private func header(_ item: DayForecast) -> some View {
        let noon = item.date.addingTimeInterval(43_200)
        let title = day == 0 ? "Today" : "\(WeatherFormat.weekday(noon, in: zone)) \(WeatherFormat.dayMonth(noon, in: zone))"
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).scaledFont(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.7))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(headline(item)).scaledFont(.system(size: 34, weight: .medium)).monospacedDigit()
                if metric == .conditions {
                    Image(systemName: item.symbol)
                        .symbolRenderingMode(.multicolor)
                        .scaledFont(.title)
                }
            }
            Text(subheadline(item)).scaledFont(.subheadline).foregroundStyle(.white.opacity(0.75))
        }
    }

    private func chart(_ item: DayForecast) -> some View {
        let points = values(item)
        let gusts: [(Date, Double)] = metric == .wind
            ? hours(of: item).compactMap { h in h.windGusts.map { (h.time, units.imperial ? $0 * 0.621371 : $0) } }
            : []
        let actual: [(Date, Double)] = metric == .feelsLike
            ? hours(of: item).map { ($0.time, units.degrees($0.temperature)) }
            : []
        let all = points.map(\.1) + gusts.map(\.1) + actual.map(\.1)
        let low = all.min() ?? 0, high = all.max() ?? 1
        let pad = max((high - low) * 0.15, metric == .precipitation ? 0.5 : 1)
        let floor = metric.isBars || metric == .uvIndex || metric == .humidity || metric == .wind ? 0 : low - pad
        let now = Date()
        return Chart {
            ForEach(points, id: \.0) { time, value in
                if metric.isBars {
                    BarMark(x: .value("Hour", time, unit: .hour), y: .value(metric.title, value))
                        .foregroundStyle(metric.color.gradient)
                } else {
                    AreaMark(x: .value("Hour", time), yStart: .value("Base", floor), yEnd: .value(metric.title, value))
                        .foregroundStyle(LinearGradient(colors: [metric.color.opacity(0.4), metric.color.opacity(0.02)],
                                                        startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("Hour", time), y: .value(metric.title, value), series: .value("Series", "main"))
                        .foregroundStyle(metric.color)
                        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
                        .interpolationMethod(.catmullRom)
                }
            }
            ForEach(gusts, id: \.0) { time, value in
                LineMark(x: .value("Hour", time), y: .value("Gusts", value), series: .value("Series", "gusts"))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .interpolationMethod(.catmullRom)
            }
            ForEach(actual, id: \.0) { time, value in
                LineMark(x: .value("Hour", time), y: .value("Actual", value), series: .value("Series", "actual"))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .interpolationMethod(.catmullRom)
            }
            if day == 0, now >= item.date, now < item.date.addingTimeInterval(86_400) {
                RuleMark(x: .value("Now", now))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartYScale(domain: floor...(high + pad))
        .chartXScale(domain: item.date...item.date.addingTimeInterval(86_400))
        .chartXAxis {
            AxisMarks(values: (0...4).map { item.date.addingTimeInterval(Double($0) * 6 * 3600) }) { value in
                AxisGridLine().foregroundStyle(.white.opacity(0.15))
                AxisValueLabel {
                    if let date = value.as(Date.self) { Text(WeatherFormat.hour(date, in: zone)) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing) { value in
                AxisGridLine().foregroundStyle(.white.opacity(0.15))
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(axisLabel(v)) }
                }
            }
        }
        .padding(12)
        .weatherPanel(cornerRadius: 16)
    }

    /// The conditions view's second chart: chance of precipitation per hour.
    private func chanceChart(_ item: DayForecast) -> some View {
        let points = hours(of: item).map { ($0.time, $0.precipitationProbability ?? 0) }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Chance of Precipitation").scaledFont(.subheadline.weight(.medium))
            Chart {
                ForEach(points, id: \.0) { time, chance in
                    BarMark(x: .value("Hour", time, unit: .hour), y: .value("Chance", chance))
                        .foregroundStyle(Color(red: 0.4, green: 0.7, blue: 1).gradient)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: item.date...item.date.addingTimeInterval(86_400))
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                    AxisGridLine().foregroundStyle(.white.opacity(0.15))
                    AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") }
                }
            }
        }
        .padding(12)
        .weatherPanel(cornerRadius: 16)
    }

    private func axisLabel(_ value: Double) -> String {
        switch metric {
        case .conditions, .feelsLike: "\(Int(value.rounded()))°"
        case .precipitation: units.imperial ? String(format: "%.2f", value) : String(format: "%.1f", value)
        case .humidity: "\(Int(value))%"
        case .pressure: units.imperial ? String(format: "%.2f", value) : "\(Int(value))"
        default: "\(Int(value.rounded()))"
        }
    }

    // MARK: - Words

    private func format(_ value: Double) -> String {
        switch metric {
        case .conditions, .feelsLike: "\(Int(value.rounded()))°"
        case .uvIndex: "\(Int(value.rounded()))"
        case .wind: "\(Int(value.rounded())) \(units.windUnit)"
        case .precipitation: units.imperial ? String(format: "%.2f in", value) : String(format: "%.1f mm", value)
        case .humidity: "\(Int(value.rounded()))%"
        case .visibility: value >= 10 ? "\(Int(value.rounded())) \(metric.unit(units))" : String(format: "%.1f %@", value, metric.unit(units))
        case .pressure: units.imperial ? String(format: "%.2f inHg", value) : "\(Int(value.rounded())) hPa"
        }
    }

    private func headline(_ item: DayForecast) -> String {
        let v = values(item).map(\.1)
        let low = v.min() ?? 0, high = v.max() ?? 0
        switch metric {
        case .conditions: return "Min \(units.temperature(item.low))  Max \(units.temperature(item.high))"
        case .feelsLike: return "\(format(low)) to \(format(high))"
        case .uvIndex: return "\(format(high)) \(Self.uvCategory(high))"
        case .wind: return "Up to \(format(high))"
        case .precipitation: return format(v.reduce(0, +))
        case .humidity: return format(v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count))
        case .visibility: return "\(format(low)) to \(format(high))"
        case .pressure: return format(v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count))
        }
    }

    private func subheadline(_ item: DayForecast) -> String {
        switch metric {
        case .conditions: return WeatherCondition(code: item.code).name
        case .feelsLike: return "Actual: \(units.temperature(item.low)) to \(units.temperature(item.high))"
        case .uvIndex: return "Daily maximum"
        case .wind:
            let gust = hours(of: item).compactMap(\.windGusts).max()
            return gust.map { "Gusts to \(units.wind($0))" } ?? ""
        case .precipitation:
            return item.precipitationProbability.map { "Chance up to \(Int($0))%" } ?? "Total for the day"
        case .humidity: return "Average for the day"
        case .visibility: return "Lowest to highest"
        case .pressure: return "Average for the day"
        }
    }

    private func summary(_ item: DayForecast) -> String {
        let list = hours(of: item)
        let v = values(item)
        let peak = v.max { $0.1 < $1.1 }
        switch metric {
        case .conditions:
            var text = "\(WeatherCondition(code: item.code).name), with a high of \(units.temperature(item.high)) and a low of \(units.temperature(item.low))."
            if let chance = item.precipitationProbability, chance >= 30 {
                text += " \(Int(chance))% chance of precipitation."
            }
            if let normal = normals?.normal(on: item.date.addingTimeInterval(43_200), in: zone) {
                let difference = Int((units.degrees(item.high) - units.degrees(normal.high)).rounded())
                text += " The usual for this date is a high of \(units.temperature(normal.high)) and a low of \(units.temperature(normal.low))"
                text += difference == 0 ? "." : ", so the high is \(abs(difference))° \(difference > 0 ? "above" : "below") average."
            }
            return text
        case .uvIndex:
            guard let peak else { return "" }
            var text = "The UV index peaks at \(Int(peak.1.rounded())) (\(Self.uvCategory(peak.1))) around \(WeatherFormat.time(peak.0, in: zone))."
            let strong = v.filter { $0.1 >= 3 }
            if let first = strong.first, let last = strong.last {
                text += " Use sun protection from \(WeatherFormat.time(first.0, in: zone)) to \(WeatherFormat.time(last.0.addingTimeInterval(3600), in: zone))."
            }
            return text
        case .wind:
            guard let peak else { return "" }
            let directions = list.compactMap(\.windDirection)
            let mean = directions.isEmpty ? nil : Self.meanBearing(directions)
            var text = "Wind up to \(format(peak.1)) around \(WeatherFormat.time(peak.0, in: zone))"
            if let gust = list.compactMap(\.windGusts).max() { text += ", with gusts to \(units.wind(gust))" }
            if let mean { text += ", mostly from the \(WeatherFormat.compassPoint(mean))" }
            return text + "."
        case .precipitation:
            let total = v.map(\.1).reduce(0, +)
            guard total > 0.01 else { return "No precipitation expected." }
            let wet = v.filter { $0.1 > 0.01 }
            var text = "\(format(total)) expected in total"
            if let first = wet.first, let last = wet.last {
                text += ", mostly between \(WeatherFormat.time(first.0, in: zone)) and \(WeatherFormat.time(last.0.addingTimeInterval(3600), in: zone))"
            }
            return text + "."
        case .feelsLike:
            guard let low = v.min(by: { $0.1 < $1.1 }), let high = peak else { return "" }
            return "It will feel like \(format(low.1)) at the coldest (around \(WeatherFormat.time(low.0, in: zone))) and \(format(high.1)) at the warmest (around \(WeatherFormat.time(high.0, in: zone)))."
        case .humidity:
            let dew = list.compactMap(\.dewPoint)
            var text = "Humidity ranges from \(format(v.map(\.1).min() ?? 0)) to \(format(v.map(\.1).max() ?? 0))."
            if let low = dew.min(), let high = dew.max() {
                text += " The dew point is \(units.temperature(low)) to \(units.temperature(high))."
            }
            return text
        case .visibility:
            guard let low = v.min(by: { $0.1 < $1.1 }) else { return "" }
            return low.1 < (units.imperial ? 0.6 : 1)
                ? "Fog likely: visibility drops to \(format(low.1)) around \(WeatherFormat.time(low.0, in: zone))."
                : "Visibility stays at \(format(low.1)) or better."
        case .pressure:
            guard let first = v.first, let last = v.last else { return "" }
            let change = last.1 - first.1
            let threshold = units.imperial ? 0.03 : 1.0
            let trend = abs(change) < threshold ? "steady" : change > 0 ? "rising" : "falling"
            return "Pressure is \(trend) through the day, from \(format(first.1)) to \(format(last.1))."
        }
    }

    public static func uvCategory(_ index: Double) -> String {
        switch index {
        case ..<3: "Low"
        case ..<6: "Moderate"
        case ..<8: "High"
        case ..<11: "Very High"
        default: "Extreme"
        }
    }

    /// The average of compass bearings (circular mean).
    private static func meanBearing(_ degrees: [Double]) -> Double {
        let x = degrees.map { cos($0 * .pi / 180) }.reduce(0, +)
        let y = degrees.map { sin($0 * .pi / 180) }.reduce(0, +)
        let mean = atan2(y, x) * 180 / .pi
        return mean < 0 ? mean + 360 : mean
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
