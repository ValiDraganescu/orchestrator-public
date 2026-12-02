import SwiftUI

/// An RGB colour that can be mixed and dimmed (SwiftUI's `Color` can't
/// be interpolated directly).
public struct RGB: Equatable {
    public var r: Double, g: Double, b: Double

    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }

    public func mix(_ other: RGB, _ t: Double) -> RGB {
        RGB(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t)
    }

    public func scaled(_ k: Double) -> RGB { RGB(r * k, g * k, b * k) }

    public var color: Color { Color(red: r, green: g, blue: b) }
}

/// Every colour the drawn scene uses, worked out once from the context:
/// the sky for the light and the weather, the land and trees for the
/// season, then everything on the ground lit for the time of day.
public struct ScenePalette {
    public let skyTop: RGB, skyMid: RGB, skyHorizon: RGB
    public let mountains: RGB
    public let groundFar: RGB, groundNear: RGB
    public let blades: RGB
    public let canopy: [RGB]
    public let trunk: RGB
    public let walls: RGB, wallsShade: RGB, roof: RGB
    public let windows: RGB
    public let water: RGB
    public let snow: RGB
    public let bodyLight: RGB

    public init(_ context: SceneContext) {
        let overcast = Self.overcast(context.kind)

        // Sky.
        var sky: (RGB, RGB, RGB)
        let grey: RGB
        switch context.phase {
        case .dawn:
            sky = (RGB(0.22, 0.29, 0.54), RGB(0.76, 0.58, 0.68), RGB(0.99, 0.80, 0.64))
            grey = RGB(0.52, 0.50, 0.55)
        case .day:
            sky = (RGB(0.37, 0.58, 0.84), RGB(0.60, 0.76, 0.92), RGB(0.86, 0.90, 0.95))
            grey = RGB(0.60, 0.64, 0.70)
        case .dusk:
            sky = (RGB(0.13, 0.17, 0.43), RGB(0.60, 0.32, 0.56), RGB(0.96, 0.52, 0.46))
            grey = RGB(0.45, 0.42, 0.48)
        case .night:
            sky = (RGB(0.03, 0.05, 0.16), RGB(0.08, 0.11, 0.29), RGB(0.20, 0.21, 0.42))
            grey = RGB(0.12, 0.13, 0.18)
        }
        sky = (sky.0.mix(grey.scaled(0.85), overcast), sky.1.mix(grey, overcast), sky.2.mix(grey.scaled(1.1), overcast))
        skyTop = sky.0; skyMid = sky.1; skyHorizon = sky.2

        // Light on the ground.
        let light: (tint: RGB, amount: Double, brightness: Double)
        switch context.phase {
        case .dawn: light = (RGB(1.0, 0.70, 0.62), 0.25, 0.85)
        case .day: light = (RGB(1, 1, 1), 0, 1)
        case .dusk: light = (RGB(0.75, 0.38, 0.55), 0.35, 0.72)
        case .night: light = (RGB(0.12, 0.16, 0.36), 0.55, 0.42)
        }
        let dull = 1 - overcast * 0.22
        func lit(_ c: RGB) -> RGB {
            c.mix(grey, overcast * 0.35).mix(light.tint, light.amount).scaled(light.brightness * dull)
        }

        // The season.
        let land: (far: RGB, near: RGB, blades: RGB, canopy: [RGB])
        switch context.season {
        case .spring:
            land = (RGB(0.60, 0.76, 0.46), RGB(0.40, 0.60, 0.32), RGB(0.50, 0.74, 0.38),
                    [RGB(0.99, 0.78, 0.84), RGB(0.96, 0.64, 0.74), RGB(0.98, 0.88, 0.90)])
        case .summer:
            land = (RGB(0.66, 0.72, 0.38), RGB(0.42, 0.55, 0.26), RGB(0.80, 0.74, 0.42),
                    [RGB(0.31, 0.50, 0.26), RGB(0.40, 0.60, 0.31), RGB(0.26, 0.42, 0.23)])
        case .autumn:
            land = (RGB(0.88, 0.60, 0.50), RGB(0.80, 0.40, 0.37), RGB(0.95, 0.48, 0.45),
                    [RGB(0.93, 0.41, 0.33), RGB(0.99, 0.57, 0.40), RGB(0.82, 0.31, 0.29)])
        case .winter:
            land = (RGB(0.72, 0.66, 0.58), RGB(0.55, 0.47, 0.40), RGB(0.70, 0.62, 0.50), [])
        }
        let snowColor = RGB(0.93, 0.95, 0.99)
        let far = context.snowyGround ? snowColor : land.far
        let near = context.snowyGround ? RGB(0.84, 0.88, 0.95) : land.near
        groundFar = lit(far)
        groundNear = lit(near)
        blades = lit(context.snowyGround ? RGB(0.66, 0.60, 0.50) : land.blades)
        canopy = land.canopy.map(lit)
        trunk = lit(RGB(0.30, 0.22, 0.20))
        walls = lit(RGB(0.62, 0.52, 0.48))
        wallsShade = lit(RGB(0.46, 0.38, 0.37))
        roof = lit(RGB(0.32, 0.29, 0.34))
        snow = lit(snowColor)
        mountains = skyHorizon.mix(RGB(0.42, 0.40, 0.62), 0.45).scaled(context.phase == .night ? 0.7 : 0.92)
        water = skyMid.mix(skyHorizon, 0.5).scaled(0.9)
        windows = context.phase == .night || context.phase == .dusk || overcast > 0.6
            ? RGB(1.0, 0.82, 0.52) : lit(RGB(0.34, 0.38, 0.46))
        bodyLight = context.phase == .night ? RGB(0.90, 0.93, 0.88) : RGB(1.0, 0.95, 0.85)
    }

    /// How grey the sky is, 0 (clear) … 1.
    public static func overcast(_ kind: WeatherCondition.Kind) -> Double {
        switch kind {
        case .clear: return 0
        case .partlyCloudy: return 0.15
        case .cloudy: return 0.55
        case .fog: return 0.6
        case .drizzle: return 0.6
        case .rain, .sleet: return 0.7
        case .snow: return 0.6
        case .thunder: return 0.8
        }
    }
}
