import SwiftUI

/// The weather laid over a painted scene. The paintings are clear-sky, so
/// this greys the sky when it's overcast, drifts soft clouds across it,
/// dims the land under rain, hazes the valley in fog and flashes for
/// thunder. The drift and the flash come from `weatherSceneMotion`; rain
/// and snow are `WeatherSceneView`'s.
public struct PaintedWeather: View {
    @Environment(\.weatherSceneMotion) private var motion
    public let context: SceneContext
    public var animated = true
    public var framing: WeatherSceneView.Framing = .page

    /// Where the paintings put the horizon (fraction of the height): the
    /// winter set sits higher than the other seasons. The 1:2 paintings
    /// are the 2:3 originals with a quarter more land below.
    private var horizon: CGFloat {
        let classic: CGFloat = context.season == .winter ? 0.48 : 0.57
        return framing == .classic ? classic : classic * 0.75
    }

    public var body: some View {
        let overcast = ScenePalette.overcast(context.kind)
        let tone = Tone(context.phase)
        ZStack {
            // Grey sky: strongest at the top, thinning towards the horizon
            // so the far ridges still read.
            LinearGradient(stops: [.init(color: tone.sky.opacity(overcast * 0.92), location: 0),
                                   .init(color: tone.sky.opacity(overcast * 0.8), location: 0.4),
                                   .init(color: tone.sky.opacity(overcast * 0.45), location: horizon),
                                   .init(color: tone.sky.opacity(overcast * 0.12), location: 0.75),
                                   .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            // The land loses its light under a heavy sky.
            LinearGradient(stops: [.init(color: .clear, location: horizon - 0.06),
                                   .init(color: .black.opacity(overcast * 0.32), location: horizon + 0.04),
                                   .init(color: .black.opacity(overcast * 0.38), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            if let clouds = CloudBank.Density(context.kind) {
                motion.clouds(clouds, tone.light, tone.shade, animated)
                    .opacity(tone.cloudOpacity)
            }
            if context.kind == .fog {
                LinearGradient(stops: [.init(color: tone.fog.opacity(0.15), location: 0),
                                       .init(color: tone.fog.opacity(0.35), location: 0.4),
                                       .init(color: tone.fog.opacity(0.75), location: horizon + 0.02),
                                       .init(color: tone.fog.opacity(0.55), location: 0.8),
                                       .init(color: tone.fog.opacity(0.35), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            if context.kind == .thunder, animated {
                motion.lightning()
            }
        }
        .allowsHitTesting(false)
    }

    /// Colours of the weather for the light: a dusk sky greys warm, a
    /// night sky stays dark.
    private struct Tone {
        public let sky: Color
        public let fog: Color
        public let cloudOpacity: Double
        public let light: Color
        public let shade: Color

        public init(_ phase: SceneContext.Phase) {
            switch phase {
            case .dawn:
                sky = Color(red: 0.55, green: 0.53, blue: 0.58)
                fog = Color(red: 0.86, green: 0.82, blue: 0.82)
                light = Color(red: 1.0, green: 0.86, blue: 0.80); shade = Color(red: 0.50, green: 0.47, blue: 0.53)
                cloudOpacity = 0.8
            case .day:
                sky = Color(red: 0.62, green: 0.65, blue: 0.70)
                fog = Color(red: 0.88, green: 0.89, blue: 0.91)
                light = .white; shade = Color(red: 0.55, green: 0.58, blue: 0.63)
                cloudOpacity = 0.85
            case .dusk:
                sky = Color(red: 0.40, green: 0.37, blue: 0.44)
                fog = Color(red: 0.62, green: 0.58, blue: 0.62)
                light = Color(red: 0.98, green: 0.72, blue: 0.62); shade = Color(red: 0.36, green: 0.32, blue: 0.40)
                cloudOpacity = 0.75
            case .night:
                sky = Color(red: 0.09, green: 0.10, blue: 0.14)
                fog = Color(red: 0.30, green: 0.32, blue: 0.38)
                light = Color(red: 0.36, green: 0.38, blue: 0.46); shade = Color(red: 0.12, green: 0.13, blue: 0.17)
                cloudOpacity = 0.6
            }
        }
    }
}

/// The cloud deck standing still: two banks side by side, as the
/// iPhone's drifting deck lays them out before it slides them.
public struct StillClouds: View {
    public let density: CloudBank.Density
    public let light: Color
    public let shade: Color

    public var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                CloudBank(density: density, light: light, shade: shade)
                CloudBank(density: density, light: light, shade: shade)
            }
            .frame(width: geo.size.width * 2, height: geo.size.height)
        }
    }
}

/// One screen-width of clouds; its right edge continues into its left
/// edge so two copies side by side tile.
public struct CloudBank: View, Equatable {
    public enum Density: Sendable {
        case scattered, broken, overcast

        public init?(_ kind: WeatherCondition.Kind) {
            switch kind {
            case .clear: return nil
            case .partlyCloudy: self = .scattered
            case .cloudy, .drizzle, .fog: self = .broken
            case .rain, .sleet, .snow, .thunder: self = .overcast
            }
        }
    }

    public let density: Density
    /// Lit tops and shaded bellies.
    public let light: Color
    public let shade: Color

    public init(density: Density, light: Color, shade: Color) {
        self.density = density
        self.light = light
        self.shade = shade
    }

    public var body: some View {
        Canvas { gc, size in
            let w = size.width, h = size.height
            // Scattered: a few thin, flat streaks high up. Overcast: a deck
            // of shaded banks with lighter tops, denser towards the horizon.
            let (count, top, depth, alpha, flat): (Int, CGFloat, CGFloat, Double, CGFloat) = switch density {
            case .scattered: (6, 0.10, 0.34, 0.32, 0.28)
            case .broken: (10, 0.04, 0.48, 0.55, 0.42)
            case .overcast: (14, 0.0, 0.56, 0.7, 0.46)
            }
            gc.addFilter(.blur(radius: density == .scattered ? 18 : 22))
            for i in 0..<count {
                let seed = Double(i) * 7.31 + 3
                let cx = CGFloat(Noise.unit(seed)) * w
                // Lower banks are flatter and wider, like real cloud decks in perspective.
                let row = CGFloat(Noise.unit(seed * 1.7))
                let cy = h * (top + row * depth)
                let cw = w * (0.3 + CGFloat(Noise.unit(seed * 2.3)) * 0.35) * (0.8 + row * 0.6)
                for puff in 0..<5 {
                    let p = Double(puff)
                    let pw = cw * CGFloat(0.35 + Noise.unit(seed + p * 1.9) * 0.35)
                    let ph = pw * flat * (1 - row * 0.35)
                    let px = cx + CGFloat(p - 2) * cw * 0.18
                    let py = cy - CGFloat(Noise.unit(seed * 3.1 + p)) * ph * 0.35
                    let belly = CGRect(x: px - pw / 2, y: py - ph * 0.3, width: pw, height: ph)
                    let top = CGRect(x: px - pw * 0.4, y: py - ph * 0.62, width: pw * 0.8, height: ph * 0.8)
                    // Draw each puff again one width over, so the bank wraps.
                    for dx in [-w, 0, w] {
                        if density != .scattered {
                            gc.fill(Path(ellipseIn: belly.offsetBy(dx: dx, dy: 0)),
                                    with: .color(shade.opacity(alpha)))
                        }
                        gc.fill(Path(ellipseIn: top.offsetBy(dx: dx, dy: 0)),
                                with: .color(light.opacity(alpha * (density == .scattered ? 1 : 0.7))))
                    }
                }
            }
        }
    }
}
