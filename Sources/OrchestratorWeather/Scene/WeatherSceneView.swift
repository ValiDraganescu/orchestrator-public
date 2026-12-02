import SwiftUI

/// The illustrated background of a weather page: a bundled painting
/// (`scene-<season>-<phase>`, or its version for the weather, e.g.
/// `…-rain`) when the app ships one, otherwise the drawn landscape — a
/// farmhouse and a tree by a lake, its colours following the place's
/// season, the light and the sky — with the weather on top.
///
/// Everything here is drawn once. What moves (drifting clouds, rain and
/// snow, the lightning flash) comes from `weatherSceneMotion`, which each
/// app sets: the iPhone's per-frame SwiftUI layers, the Mac's Core
/// Animation ones (no looping SwiftUI animation on the Mac).
public struct WeatherSceneView: View {
    public let context: SceneContext
    public var animated: Bool
    /// Full-screen backgrounds run under the bars; list thumbnails don't.
    public var fullScreen: Bool
    public var framing: Framing

    @Environment(\.weatherSceneMotion) private var motion

    /// The paintings are 1:2 with the village at mid-height, so it shows
    /// above the page's cards. `.classic` is the top 3:4 of it, the old
    /// 2:3 framing with the village low (the Lock Screen wallpaper puts
    /// the weather over the middle and the clock over the sky).
    public enum Framing: Sendable { case page, classic }

    public init(context: SceneContext, animated: Bool = true, fullScreen: Bool = true, framing: Framing = .page) {
        self.context = context
        self.animated = animated
        self.fullScreen = fullScreen
        self.framing = framing
    }

    public var body: some View {
        ZStack {
            let painting = context.painting()
            if let painting {
                let image = framing == .classic ? Self.classic(painting.image) : painting.image
                Color.clear.overlay {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
                // The weather's fractions (horizon, cloud rows, fog) are of
                // the painting, so it is laid in the painting's own frame:
                // on a wide Mac pane the painting overflows top and bottom.
                PaintingFrame(aspect: CGFloat(image.width) / CGFloat(max(image.height, 1))) {
                    if painting.carriesSky {
                        // The sky, clouds and air are painted in; thunder still flashes.
                        if context.kind == .thunder, animated { motion.lightning() }
                    } else {
                        PaintedWeather(context: context, animated: animated, framing: framing)
                    }
                }
            } else {
                DrawnLandscape(context: context)
                if context.kind == .fog { FogLayer() }
            }
            // Rain and snow have no place on the painting: they fall over the pane.
            if animated, let particle = PrecipitationParticle(context.kind) {
                motion.precipitation(particle)
            }
            // Keeps the cards and the header legible over a bright scene.
            LinearGradient(stops: [.init(color: .black.opacity(0.18), location: 0),
                                   .init(color: .clear, location: 0.35),
                                   .init(color: .clear, location: 0.6),
                                   .init(color: .black.opacity(painting == nil ? 0.3 : 0.45), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea(edges: fullScreen ? .all : [])
        // Clouds, rain and fog drift past the edges; keep them on this
        // page so they don't show over the next one while swiping.
        .clipped()
        .allowsHitTesting(false)
    }

    /// The top three quarters of a 1:2 painting (2:3, the original framing).
    public static func classic(_ image: CGImage) -> CGImage {
        guard image.height > image.width * 3 / 2,
              let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: image.width * 3 / 2))
        else { return image }
        return top
    }
}

/// What moves in a scene, set by each app (`weatherSceneMotion`). Each
/// closure gets the still scene's choice of what to draw; the app decides
/// how it moves.
public struct WeatherSceneMotion {
    /// The cloud deck over a clear-sky painting (`animated` false: drawn
    /// where it stands). Opacity is applied by the caller.
    public var clouds: (_ density: CloudBank.Density, _ light: Color, _ shade: Color, _ animated: Bool) -> AnyView
    /// The thunderstorm's flash (only asked for when animated).
    public var lightning: () -> AnyView
    /// Rain or snow falling (only asked for when animated).
    public var precipitation: (PrecipitationParticle) -> AnyView

    public init(clouds: @escaping (CloudBank.Density, Color, Color, Bool) -> AnyView,
                lightning: @escaping () -> AnyView,
                precipitation: @escaping (PrecipitationParticle) -> AnyView) {
        self.clouds = clouds
        self.lightning = lightning
        self.precipitation = precipitation
    }

    /// Nothing moves: the clouds stand still, nothing falls or flashes.
    public static var still: WeatherSceneMotion {
        WeatherSceneMotion(clouds: { density, light, shade, _ in
                               AnyView(StillClouds(density: density, light: light, shade: shade))
                           },
                           lightning: { AnyView(EmptyView()) },
                           precipitation: { _ in AnyView(EmptyView()) })
    }
}

extension EnvironmentValues {
    /// What moves in `WeatherSceneView` (see `WeatherSceneMotion`).
    @Entry public var weatherSceneMotion: WeatherSceneMotion = .still
}

/// What falls from the sky for a weather kind.
public enum PrecipitationParticle: Equatable, Sendable {
    case rain(heavy: Bool), snow

    public init?(_ kind: WeatherCondition.Kind) {
        switch kind {
        case .drizzle: self = .rain(heavy: false)
        case .rain, .sleet, .thunder: self = .rain(heavy: true)
        case .snow: self = .snow
        default: return nil
        }
    }
}

/// The frame `scaledToFill` gives a picture of this aspect in the space
/// offered, centred, and clipped to that space: what is laid in it lands
/// on the same spot of the painting at any pane shape.
private struct PaintingFrame<Content: View>: View {
    let aspect: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geo in
            let size = Self.fill(aspect: aspect, in: geo.size)
            content
                .frame(width: size.width, height: size.height)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .clipped()
    }

    static func fill(aspect: CGFloat, in space: CGSize) -> CGSize {
        guard aspect > 0 else { return space }
        return CGSize(width: max(space.width, space.height * aspect), height: max(space.height, space.width / aspect))
    }
}

private struct DrawnLandscape: View {
    public let context: SceneContext

    public var body: some View {
        let palette = ScenePalette(context)
        Canvas { gc, size in
            LandscapePainter(gc: gc, size: size, palette: palette, context: context).paint()
        }
        .drawingGroup()
    }
}

private struct FogLayer: View {
    public var body: some View {
        LinearGradient(stops: [.init(color: .white.opacity(0.0), location: 0.3),
                               .init(color: .white.opacity(0.45), location: 0.58),
                               .init(color: .white.opacity(0.25), location: 0.8),
                               .init(color: .white.opacity(0.1), location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }
}

/// Deterministic pseudo-random numbers, so the scene is the same every frame.
public enum Noise {
    public static func unit(_ seed: Double) -> Double {
        let v = sin(seed) * 43_758.5453
        return v - v.rounded(.down)
    }
}
