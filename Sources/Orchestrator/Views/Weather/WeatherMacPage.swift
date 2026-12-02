import OrchestratorUI
import OrchestratorWeather
import SwiftUI

/// One place's page in the detail pane: the painting fills the pane with
/// the village in its upper half, the date, name and temperature over the
/// sky, and the cards on clear glass in a scroll, in two columns from
/// 760 pt (`WeatherPageColumns`).
struct WeatherMacPage: View {
    let place: WeatherPlace
    let forecast: WeatherForecast?
    let failure: String?
    let units: WeatherUnits
    let alerts: [WeatherAlert]
    let normals: ClimateNormals?
    /// Space kept free at the top for the search preview's bar.
    var topInset: CGFloat = 0
    var retry: (() async -> Void)?

    @Environment(\.textScale) private var textScale
    @State private var heroHeight: CGFloat = 0
    @State private var alertsHeight: CGFloat = 0

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let now = timeline.date
            let scene = sceneContext(now)
            ZStack {
                WeatherPaneScene(context: scene)
                if Self.isBright(scene) {
                    // A wide pane crops the painting's sky, so the white hero
                    // sits on the land: on snow or fog it washed out (QA
                    // 2026-11-17, McMurdo). Darken the top a little there.
                    LinearGradient(stops: [.init(color: .black.opacity(0.36), location: 0),
                                           .init(color: .black.opacity(0.26), location: 0.32),
                                           .init(color: .black.opacity(0), location: 0.6)],
                                   startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                if let forecast {
                    GeometryReader { geo in
                        content(forecast, now: now, size: geo.size)
                    }
                } else {
                    placeholder
                }
            }
            .environment(\.weatherGlassTint, scene.glassTint)
        }
        .foregroundStyle(.white)
    }

    /// A daytime scene that is mostly white: snow on the ground, or fog.
    static func isBright(_ scene: SceneContext) -> Bool {
        scene.phase != .night && (scene.snowyGround || scene.kind == .fog || scene.kind == .snow)
    }

    private func sceneContext(_ now: Date) -> SceneContext {
        guard let forecast else {
            return SceneContext(season: SceneContext.season(at: now, latitude: place.latitude, in: .current),
                                phase: .day, kind: .partlyCloudy, snowyGround: false)
        }
        return SceneContext(forecast: forecast, latitude: place.latitude, now: now)
    }

    private func content(_ forecast: WeatherForecast, now: Date, size: CGSize) -> some View {
        let padding: CGFloat = 22
        let twoColumns = WeatherPageColumns.twoColumns(width: min(size.width, WeatherPageColumns.maxWidth(textScale: textScale)),
                                                       textScale: textScale)
        let active = alerts.filter { $0.isActive(at: now) }
        // The first card starts about two thirds down the pane (higher with
        // warnings above it), so the village shows between the hero and it.
        let cardsTop = max(size.height * 0.47, size.height * 0.64 - (active.isEmpty ? 0 : alertsHeight + 14))
        let gap = max(cardsTop - padding - topInset - heroHeight, 16)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                WeatherHero(forecast: forecast, units: units, now: now, place: place)
                    .frame(maxWidth: 440, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heroHeight = $0 }
                Color.clear.frame(height: gap)
                if !active.isEmpty {
                    WeatherAlertsCard(alerts: active, timeZone: forecast.timeZone)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { alertsHeight = $0 }
                }
                if twoColumns {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(spacing: 14) { forecastCards(forecast, now: now) }
                        WeatherTilesSection(forecast: forecast, normals: normals, units: units, now: now)
                    }
                } else {
                    forecastCards(forecast, now: now)
                    WeatherTilesSection(forecast: forecast, normals: normals, units: units, now: now)
                }
                OpenMeteoCredit(forecast: forecast)
                    .frame(maxWidth: .infinity)
            }
            // A wide pane (a full-screen 2560 pt window) would make every
            // square tile half a screen tall: the page stops growing and
            // sits in the middle, the painting still fills the pane.
            .frame(maxWidth: WeatherPageColumns.maxWidth(textScale: textScale))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, padding)
            .padding(.top, padding + topInset)
            // The dock floats over the pane (its safe-area bar insets the
            // scroll); this keeps the credit clear of its shadow too.
            .padding(.bottom, 24)
        }
        .scrollIndicators(.automatic)
        // The dock's bar would otherwise lay an opaque band over the painting.
        .scrollEdgeEffectHidden(true, for: .bottom)
    }

    /// The left column on a wide pane; the top of the one column on a narrow one.
    @ViewBuilder
    private func forecastCards(_ forecast: WeatherForecast, now: Date) -> some View {
        HourlyForecastCard(forecast: forecast, units: units, now: now)
        NextHourCard(forecast: forecast, units: units, now: now)
        DailyForecastCard(forecast: forecast, units: units, now: now)
        PrecipitationMapCard(place: place, forecast: forecast, units: units)
    }

    private var placeholder: some View {
        VStack(spacing: 14) {
            if let failure {
                Image(systemName: "exclamationmark.icloud").scaledFont(.largeTitle)
                Text(failure).scaledFont(.callout).multilineTextAlignment(.center)
                if let retry {
                    Button("Try Again") { Task { await retry() } }
                        .buttonStyle(.bordered)
                }
            } else {
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The page's column rule: two columns from 760 pt of pane width, counted
/// in text sizes (a bigger text scale needs a wider pane), one below.
enum WeatherPageColumns {
    static let twoColumnWidth: CGFloat = 760
    /// The widest the cards get (in text sizes): two columns of about 560 pt,
    /// the size the page was designed at in a 1440 pt window.
    static let maxContentWidth: CGFloat = 1140

    static func maxWidth(textScale: CGFloat) -> CGFloat { maxContentWidth * max(textScale, 1) }

    static func twoColumns(width: CGFloat, textScale: CGFloat) -> Bool {
        width / max(textScale, 1) >= twoColumnWidth
    }
}

/// The painting behind the page, filling the pane. The paintings are 1:2
/// with the village about 55 % down: it lands at about a third of the
/// pane's height, the sky above it for the hero, whatever the pane's shape.
/// The scene's weather overlays sit in the painting's own frame.
struct WeatherPaneScene: View {
    let context: SceneContext

    var body: some View {
        GeometryReader { geo in
            let frame = Self.paintingFrame(in: geo.size)
            WeatherSceneView(context: context, fullScreen: false)
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
        }
        .ignoresSafeArea()
        .clipped()
        .allowsHitTesting(false)
    }

    /// Where the 1:2 painting goes in a pane of `size`: as wide as the pane
    /// (or as tall), its village at 45 % of the height, never leaving a gap.
    static func paintingFrame(in size: CGSize) -> CGRect {
        let height = max(size.width * 2, size.height)
        let width = max(size.width, size.height / 2)
        let top = min(0, max(size.height - height, size.height * 0.45 - height * 0.55))
        return CGRect(x: (size.width - width) / 2, y: top, width: width, height: height)
    }
}
