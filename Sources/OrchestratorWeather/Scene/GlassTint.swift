import SwiftUI

/// The dark colour the page's glass cards are tinted with, taken from the
/// scene behind them: the season sets the hue (moss spring, deep teal
/// summer, amber autumn, slate winter), the light shifts it (rose dawn,
/// wine dusk, navy night) and the weather pulls it towards its own sky
/// (blue-grey rain, near-black storm, grey fog, cold snow and ice).
/// Bright scenes (snow, frost, fog, day) get a stronger tint so white
/// text stays readable.
extension SceneContext {
    public var glassTint: Color {
        typealias RGB = (r: Double, g: Double, b: Double)
        func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
            (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
        }

        var rgb: RGB = switch season {
        case .spring: (0.10, 0.22, 0.15)
        case .summer: (0.05, 0.19, 0.26)
        case .autumn: (0.28, 0.14, 0.06)
        case .winter: (0.12, 0.18, 0.30)
        }
        switch phase {
        case .dawn: rgb = mix(rgb, (0.30, 0.14, 0.22), 0.4)
        case .day: break
        case .dusk: rgb = mix(rgb, (0.30, 0.11, 0.16), 0.45)
        case .night: rgb = mix(rgb, (0.03, 0.05, 0.14), 0.6)
        }
        switch paintedSky {
        case .rain: rgb = mix(rgb, (0.10, 0.14, 0.20), 0.5)
        case .storm: rgb = mix(rgb, (0.04, 0.04, 0.09), 0.65)
        case .fog: rgb = mix(rgb, (0.20, 0.21, 0.22), 0.5)
        case .snow: rgb = mix(rgb, (0.15, 0.20, 0.29), 0.45)
        case .frozen: rgb = mix(rgb, (0.09, 0.20, 0.31), 0.4)
        case nil: if kind == .cloudy { rgb = mix(rgb, (0.16, 0.17, 0.19), 0.3) }
        }

        let bright = paintedSky == .snow || paintedSky == .frozen || paintedSky == .fog
        let opacity = bright ? 0.55 : phase == .night ? 0.3 : phase == .day ? 0.38 : 0.34
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b).opacity(opacity)
    }
}

extension EnvironmentValues {
    /// Tint of `weatherPanel()` glass; the page sets it from its scene.
    @Entry public var weatherGlassTint: Color = .black.opacity(0.14)
}
