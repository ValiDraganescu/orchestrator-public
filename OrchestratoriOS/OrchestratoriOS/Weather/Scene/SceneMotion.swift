import SwiftUI

/// The iPhone's moving weather: SwiftUI layers redrawn per frame
/// (`TimelineView(.animation)`). They stay out of the shared
/// `Sources/OrchestratorWeather`, where the Mac can't have looping SwiftUI
/// animation; the shared `WeatherSceneView` asks for them through
/// `weatherSceneMotion`, set by `WeatherRootView` and the wallpaper.
extension WeatherSceneMotion {
    static var phone: WeatherSceneMotion {
        WeatherSceneMotion(clouds: { density, light, shade, animated in
                               AnyView(DriftingClouds(density: density, light: light, shade: shade, animated: animated))
                           },
                           lightning: { AnyView(LightningFlash()) },
                           precipitation: { AnyView(PrecipitationLayer(particle: $0)) })
    }
}

/// Soft cloud banks drawn once, then slid sideways (two copies, so the
/// bank wraps) — the canvas isn't redrawn per frame, only moved.
private struct DriftingClouds: View {
    let density: CloudBank.Density
    let light: Color
    let shade: Color
    let animated: Bool

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animated)) { timeline in
                let speed = density == .scattered ? 3.0 : 5.0
                let shift = CGFloat((timeline.date.timeIntervalSinceReferenceDate * speed)
                    .truncatingRemainder(dividingBy: Double(width)))
                HStack(spacing: 0) {
                    CloudBank(density: density, light: light, shade: shade).equatable()
                    CloudBank(density: density, light: light, shade: shade).equatable()
                }
                .frame(width: width * 2, height: geo.size.height)
                .offset(x: -shift)
            }
        }
    }
}

/// A brief white flash every few seconds, at uneven gaps.
struct LightningFlash: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let cycle = 9.0
            let index = (t / cycle).rounded(.down)
            let start = Noise.unit(index * 3.7) * (cycle - 1)
            let since = t - index * cycle - start
            let flash = since >= 0 && since < 0.45
                ? (since < 0.08 ? 0.5 : since < 0.14 ? 0.1 : since < 0.2 ? 0.35 : 0.35 * (1 - (since - 0.2) / 0.25))
                : 0
            Color.white.opacity(flash)
        }
    }
}

/// Rain streaks or snowflakes, drawn in one Canvas per frame.
struct PrecipitationLayer: View {
    typealias Particle = PrecipitationParticle

    let particle: Particle

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { gc, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                switch particle {
                case .rain(let heavy): drawRain(gc, size, t, count: heavy ? 90 : 45)
                case .snow: drawSnow(gc, size, t)
                }
            }
        }
    }

    private func drawRain(_ gc: GraphicsContext, _ size: CGSize, _ t: Double, count: Int) {
        var path = Path()
        for i in 0..<count {
            let seed = Double(i) * 12.9898
            let x0 = Noise.unit(seed) * (size.width + 60)
            let speed = 700 + Noise.unit(seed * 2.1) * 400
            let length = 14 + Noise.unit(seed * 3.7) * 12
            let y = (t * speed + Noise.unit(seed * 5.3) * size.height)
                .truncatingRemainder(dividingBy: size.height + length) - length
            let x = x0 - y * 0.08
            path.move(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x - length * 0.08, y: y + length))
        }
        gc.stroke(path, with: .color(.white.opacity(0.35)), lineWidth: 1.2)
    }

    private func drawSnow(_ gc: GraphicsContext, _ size: CGSize, _ t: Double) {
        for i in 0..<70 {
            let seed = Double(i) * 78.233
            let speed = 30 + Noise.unit(seed) * 40
            let radius = 1.5 + Noise.unit(seed * 1.7) * 2.5
            let y = (t * speed + Noise.unit(seed * 2.9) * size.height)
                .truncatingRemainder(dividingBy: size.height + 10) - 5
            let x = Noise.unit(seed * 4.1) * size.width + sin(t * 0.8 + seed) * 18
            let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
            gc.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.75)))
        }
    }
}
