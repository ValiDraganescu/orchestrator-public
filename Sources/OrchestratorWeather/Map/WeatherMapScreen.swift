import MapKit
import SwiftUI
#if canImport(OrchestratorUI)
import OrchestratorUI
#endif

extension EnvironmentValues {
    /// Every saved place with its temperature, for the map's bubbles.
    @Entry public var weatherMapPins: [WeatherMapPin] = []
    /// Where the map's frames come from (a test gives a fixed timeline,
    /// so nothing is fetched).
    @Entry public var weatherMapTimeline: @Sendable (WeatherMapLayer) async -> WeatherMapTimeline = { await WeatherMapTimeline.load($0) }
}

/// The full-screen map: radar for the past two hours then the forecast,
/// played or scrubbed on one slider; precipitation, temperature or wind.
public struct WeatherMapScreen: View {
    public let place: WeatherPlace
    public let timeZone: TimeZone
    public let units: WeatherUnits
    public let pins: [WeatherMapPin]
    /// Set where the map replaces a page (the Mac's pane): a back button
    /// named after the place, and Escape, call it instead of dismissing.
    public var onBack: (() -> Void)?

    public init(place: WeatherPlace, timeZone: TimeZone, units: WeatherUnits, pins: [WeatherMapPin], onBack: (() -> Void)? = nil) {
        self.place = place
        self.timeZone = timeZone
        self.units = units
        self.pins = pins
        self.onBack = onBack
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.weatherMapTimeline) private var loadTimeline
    #if DEBUG
    // `-WeatherMapLayer wind` / `-WeatherMapStep 5` (Simulator): open on a layer, steps from now.
    @State private var layer = WeatherMapLayer(rawValue: UserDefaults.standard.string(forKey: "WeatherMapLayer") ?? "") ?? .precipitation
    #else
    @State private var layer: WeatherMapLayer = .precipitation
    #endif
    @State private var timeline: WeatherMapTimeline?
    @State private var index: Double = 0
    @State private var playing = false
    @State private var recenter = 0

    private var frame: WeatherMapFrame? {
        guard let timeline, !timeline.frames.isEmpty else { return nil }
        return timeline.frames[min(max(Int(index), 0), timeline.frames.count - 1)]
    }

    public var body: some View {
        ZStack {
            WeatherRadarMap(center: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
                            span: 900_000, frame: frame, opacity: layer.opacity, pins: pins,
                            recenter: recenter)
                .ignoresSafeArea()
            VStack {
                topBar
                Spacer()
                controls
            }
            .padding(.horizontal, 12)
        }
        // In a pane (`onBack`), only the map is dark: a preferred scheme
        // would turn the whole window dark.
        .modifier(DarkMap(inPane: onBack != nil))
        .foregroundStyle(.white)
        .task(id: layer) {
            playing = false
            let loaded = await loadTimeline(layer)
            timeline = loaded
            var start = loaded.nowIndex
            #if DEBUG
            start = min(start + UserDefaults.standard.integer(forKey: "WeatherMapStep"), loaded.frames.count - 1)
            #endif
            index = Double(start)
        }
        .task(id: playing) {
            guard playing else { return }
            while !Task.isCancelled, let count = timeline?.frames.count, count > 1 {
                // Radar steps are 10 minutes, forecast steps an hour: give the
                // hours a little longer on screen.
                try? await Task.sleep(for: .milliseconds(frame?.isRadar == true ? 450 : 650))
                guard !Task.isCancelled else { return }
                index = Int(index) + 1 >= count ? 0 : index + 1
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if let onBack {
                Button(action: onBack) {
                    Label(place.name, systemImage: "chevron.left")
                        .scaledFont(.headline)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .weatherPanel(cornerRadius: 22)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Back to \(place.name)")
            } else {
                CircleButton(systemImage: "xmark", label: "Close") { dismiss() }
            }
            Spacer()
            // With a back button (the Mac) "Back to …" is that button's name.
            CircleButton(systemImage: "location", label: onBack == nil ? "Back to \(place.name)" : "Show \(place.name)") {
                recenter += 1
            }
            Menu {
                Picker("Map", selection: $layer) {
                    ForEach(WeatherMapLayer.allCases) { layer in
                        Label(layer.title, systemImage: layer.systemImage).tag(layer)
                    }
                }
            } label: {
                Image(systemName: "square.3.layers.3d")
                    .scaledFont(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .weatherPanel(cornerRadius: 22)
            }
            .menuIndicator(.hidden)
            .macPlainButton()
            .accessibilityLabel("Map layer")
        }
        .padding(.top, 4)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button {
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .scaledFont(.title3)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .macPlainButton()
                .disabled((timeline?.frames.count ?? 0) < 2)
                .accessibilityLabel(playing ? "Pause" : "Play")
                VStack(alignment: .leading, spacing: 2) {
                    Text(layer.title).scaledFont(.headline)
                    Text(timeLabel).scaledFont(.subheadline).foregroundStyle(.white.opacity(0.8))
                        .monospacedDigit()
                }
                Spacer()
            }
            if let timeline, timeline.frames.count > 1 {
                Slider(value: $index, in: 0...Double(timeline.frames.count - 1), step: 1) { editing in
                    if editing { playing = false }
                }
                .tint(.white)
                sliderCaption(timeline)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            LegendBar(legend: .for(layer, units: units))
            Text(credit)
                .scaledFont(.caption2)
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(16)
        .weatherPanel()
        .padding(.bottom, 8)
    }

    private func sliderCaption(_ timeline: WeatherMapTimeline) -> some View {
        let radarCount = timeline.frames.filter(\.isRadar).count
        return HStack {
            Text(radarCount > 0 ? "Radar, past 2 h" : "Forecast")
            Spacer()
            if radarCount > 0 { Text("Forecast, next \(WeatherMapTimeline.forecastHours) h") }
        }
        .scaledFont(.caption)
        .foregroundStyle(.white.opacity(0.6))
    }

    private var credit: String {
        layer == .precipitation
            ? "Radar © RainViewer · Forecast © WeatherAPI.com · Map © Apple"
            : "Forecast © WeatherAPI.com · Map © Apple"
    }

    private var timeLabel: String {
        guard let timeline, let frame else { return "Loading…" }
        let now = Date()
        let isNow = Int(index) == timeline.nowIndex
        let clock = WeatherFormat.time(frame.date, in: timeZone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day: String
        if calendar.isDate(frame.date, inSameDayAs: now) {
            day = ""
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                  calendar.isDate(frame.date, inSameDayAs: tomorrow) {
            day = "Tomorrow "
        } else {
            day = WeatherFormat.weekday(frame.date, in: timeZone) + " "
        }
        if isNow { return "Now · \(clock)" }
        let minutes = Int((frame.date.timeIntervalSince(now) / 60).rounded())
        let relative = minutes < 0
            ? "\(-minutes) min ago"
            : minutes < 90 ? "in \(minutes) min" : "in \(Int((Double(minutes) / 60).rounded())) h"
        return "\(day)\(clock) · \(relative)"
    }
}

private struct DarkMap: ViewModifier {
    let inPane: Bool

    func body(content: Content) -> some View {
        if inPane {
            content.environment(\.colorScheme, .dark)
        } else {
            content.preferredColorScheme(.dark)
        }
    }
}

private struct CircleButton: View {
    public let systemImage: String
    public let label: String
    public let action: () -> Void

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .scaledFont(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .weatherPanel(cornerRadius: 22)
        }
        .macPlainButton()
        .accessibilityLabel(label)
    }
}

extension View {
    /// On the Mac a default button or menu draws a bezel around its
    /// label; the map's controls are their own glass. The iPhone keeps its style.
    @ViewBuilder
    func macPlainButton() -> some View {
        #if os(macOS)
        buttonStyle(.plain)
        #else
        self
        #endif
    }
}

/// The layer's colour key: a gradient bar with labels spread under it.
public struct LegendBar: View {
    public let legend: WeatherMapLegend

    public var body: some View {
        VStack(spacing: 4) {
            Capsule()
                .fill(LinearGradient(colors: legend.colors, startPoint: .leading, endPoint: .trailing))
                .frame(height: 6)
            HStack {
                ForEach(Array(legend.labels.enumerated()), id: \.offset) { offset, label in
                    if offset > 0 { Spacer(minLength: 0) }
                    Text(label)
                }
            }
            .scaledFont(.caption2.weight(.medium))
            .foregroundStyle(.white.opacity(0.75))
        }
    }
}
