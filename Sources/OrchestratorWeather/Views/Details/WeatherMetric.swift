import SwiftUI

/// What the day details chart shows. Each tile on the page opens its own.
public enum WeatherMetric: String, CaseIterable, Identifiable {
    case conditions, uvIndex, wind, precipitation, feelsLike, humidity, visibility, pressure

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .conditions: "Conditions"
        case .uvIndex: "UV Index"
        case .wind: "Wind"
        case .precipitation: "Precipitation"
        case .feelsLike: "Feels Like"
        case .humidity: "Humidity"
        case .visibility: "Visibility"
        case .pressure: "Pressure"
        }
    }

    public var systemImage: String {
        switch self {
        case .conditions: "thermometer.medium"
        case .uvIndex: "sun.max.fill"
        case .wind: "wind"
        case .precipitation: "umbrella.fill"
        case .feelsLike: "thermometer.variable"
        case .humidity: "humidity.fill"
        case .visibility: "eye.fill"
        case .pressure: "gauge.with.dots.needle.33percent"
        }
    }

    /// The hour's value for the chart, in display units.
    public func value(_ hour: HourForecast, units: WeatherUnits) -> Double? {
        switch self {
        case .conditions: units.degrees(hour.temperature)
        case .uvIndex: hour.uvIndex
        case .wind: hour.windSpeed.map { units.imperial ? $0 * 0.621371 : $0 }
        case .precipitation: hour.precipitation * (units.imperial ? 1 / 25.4 : 1)
        case .feelsLike: hour.apparentTemperature.map(units.degrees)
        case .humidity: hour.humidity
        case .visibility: hour.visibility.map { units.imperial ? $0 / 1609.34 : $0 / 1000 }
        case .pressure: hour.pressure.map { units.imperial ? $0 * 0.02953 : $0 }
        }
    }

    public func unit(_ units: WeatherUnits) -> String {
        switch self {
        case .conditions, .feelsLike: "°"
        case .uvIndex: ""
        case .wind: units.windUnit
        case .precipitation: units.imperial ? "in" : "mm"
        case .humidity: "%"
        case .visibility: units.imperial ? "mi" : "km"
        case .pressure: units.pressureUnit
        }
    }

    public var color: Color {
        switch self {
        case .conditions, .feelsLike: Color(red: 1, green: 0.75, blue: 0.3)
        case .uvIndex: Color(red: 0.75, green: 0.45, blue: 1)
        case .wind: Color(red: 0.45, green: 0.85, blue: 0.95)
        case .precipitation: Color(red: 0.4, green: 0.7, blue: 1)
        case .humidity: Color(red: 0.4, green: 0.85, blue: 0.75)
        case .visibility: Color(white: 0.85)
        case .pressure: Color(red: 0.95, green: 0.6, blue: 0.75)
        }
    }

    /// Bars (amounts per hour) or a line.
    public var isBars: Bool { self == .precipitation }
}
