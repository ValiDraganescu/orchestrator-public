import SwiftUI

/// What a warning is about, read from its event name: MeteoAlarm's
/// awareness types (Wind, Snow/Ice, Thunderstorm, Fog, High / Low
/// Temperature, Coastal Event, Forest Fire, Avalanche, Rain, Flood,
/// Rain-Flood, Marine Hazard, Drought) and the NWS's extreme events
/// (Tornado, Hurricane, Tsunami, Blizzard, Ice Storm, Extreme Heat / Cold,
/// Red Flag, Storm Surge, Dust Storm…). Each gets its own symbol, colours,
/// the number that matters for it and what to do. Shared by the app and
/// the Live Activity.
enum SevereHazard: String, Codable, CaseIterable, Hashable {
    case wind, thunderstorm, tornado, hurricane, rain, flood, snow, ice, fog
    case heat, cold, fire, coastal, tsunami, avalanche, dust, drought, other

    init(event: String) {
        let e = event.lowercased()
        func has(_ words: String...) -> Bool { words.contains { e.contains($0) } }
        self = if has("tornado") { .tornado }
            else if has("hurricane", "tropical", "typhoon", "cyclone") { .hurricane }
            else if has("tsunami") { .tsunami }
            else if has("flood") { .flood }
            else if has("thunder", "lightning", "severe storm") { .thunderstorm }
            else if has("avalanche") { .avalanche }
            else if has("blizzard", "snow", "winter storm") { .snow }
            else if has("ice", "freez", "sleet", "glaze") { .ice }
            else if has("fog") { .fog }
            else if has("heat", "high temp") { .heat }
            else if has("cold", "low temp", "frost", "wind chill") { .cold }
            else if has("fire", "red flag") { .fire }
            else if has("coastal", "surge", "surf", "marine", "rip current", "sea") { .coastal }
            else if has("dust", "sand") { .dust }
            else if has("drought") { .drought }
            else if has("wind", "gale", "storm") { .wind }
            else if has("rain", "precipitation") { .rain }
            else { .other }
    }

    var symbol: String {
        switch self {
        case .wind: "wind"
        case .thunderstorm: "cloud.bolt.rain.fill"
        case .tornado: "tornado"
        case .hurricane: "hurricane"
        case .rain: "cloud.heavyrain.fill"
        case .flood: "water.waves"
        case .snow: "cloud.snow.fill"
        case .ice: "snowflake"
        case .fog: "cloud.fog.fill"
        case .heat: "thermometer.sun.fill"
        case .cold: "thermometer.snowflake"
        case .fire: "flame.fill"
        case .coastal: "water.waves.and.arrow.trianglehead.up"
        case .tsunami: "water.waves.and.arrow.trianglehead.up"
        case .avalanche: "mountain.2.fill"
        case .dust: "sun.dust.fill"
        case .drought: "sun.max.trianglebadge.exclamationmark.fill"
        case .other: "exclamationmark.triangle.fill"
        }
    }

    /// The hazard's own colour, for its badge and chart.
    var tint: Color {
        let (r, g, b) = tintRGB
        return Color(red: r, green: g, blue: b)
    }

    var tintRGB: (Double, Double, Double) {
        switch self {
        case .wind: (0.42, 0.85, 0.82)
        case .thunderstorm: (0.72, 0.58, 1.0)
        case .tornado, .hurricane: (0.78, 0.62, 0.98)
        case .rain: (0.42, 0.72, 1.0)
        case .flood, .tsunami, .coastal: (0.30, 0.62, 1.0)
        case .snow, .ice, .cold: (0.70, 0.88, 1.0)
        case .fog: (0.80, 0.82, 0.86)
        case .heat: (1.0, 0.55, 0.30)
        case .fire: (1.0, 0.48, 0.18)
        case .avalanche: (0.86, 0.92, 1.0)
        case .dust, .drought: (0.95, 0.75, 0.42)
        case .other: (1.0, 0.36, 0.33)
        }
    }

    /// Two short things to do, the first the most important.
    var advice: [String] {
        switch self {
        case .wind: ["Stay indoors, away from windows", "Keep clear of trees, scaffolding and power lines"]
        case .thunderstorm: ["Shelter in a building, not under trees", "Keep off open ground and out of water"]
        case .tornado: ["Go to an inside room on the lowest floor", "Keep away from windows"]
        case .hurricane: ["Follow evacuation orders", "Stay inside, away from windows"]
        case .rain: ["Avoid underpasses and low roads", "Never drive through standing water"]
        case .flood: ["Move to higher ground if water rises", "Never walk or drive through flood water"]
        case .snow: ["Travel only if you must", "Carry warm clothes, water and a charged phone"]
        case .ice: ["Expect black ice on roads and pavements", "Drive slowly and leave long gaps"]
        case .fog: ["Use dipped headlights and slow down", "Leave a long gap to the car ahead"]
        case .heat: ["Stay out of the sun from 11:00 to 18:00", "Drink water often; check on older people"]
        case .cold: ["Cover skin and limit time outside", "Keep pipes and pets from freezing"]
        case .fire: ["No fires, barbecues or cigarettes outdoors", "Be ready to leave if told to"]
        case .coastal: ["Keep away from the shore and piers", "Waves can sweep people off their feet"]
        case .tsunami: ["Move inland or to high ground now", "Stay away until officials say it's safe"]
        case .avalanche: ["Stay off steep slopes", "Respect closed runs and roads"]
        case .dust: ["Stay inside with the windows shut", "Pull over if you can't see the road"]
        case .drought: ["Save water", "No outdoor burning"]
        case .other: ["Follow the authorities' advice", "Keep checking the warning"]
        }
    }

    /// The hourly series that shows the hazard building and easing.
    enum Series: String, Codable { case gusts, precipitation, temperature, visibility, none }

    var series: Series {
        switch self {
        case .wind, .tornado, .hurricane, .fire, .dust, .coastal: .gusts
        case .thunderstorm, .rain, .flood, .snow: .precipitation
        case .heat, .cold, .ice: .temperature
        case .fog: .visibility
        case .tsunami, .avalanche, .drought, .other: .none
        }
    }
}
