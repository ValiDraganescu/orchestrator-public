import ActivityKit
import SwiftUI
import WidgetKit

/// The red-warning Live Activity: on the Lock Screen a panel in the
/// wallpaper's stage colour (so it blends into the picture), in the
/// Dynamic Island the hazard and its number.
struct SevereWeatherActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SevereWeatherAttributes.self) { context in
            SevereWeatherActivityView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(context.state.stageColor.opacity(0.8))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HazardBadge(hazard: state.hazard, size: 44).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(context.attributes.placeName).font(.caption.weight(.semibold)).lineLimit(1)
                        if let temperature = state.temperature {
                            Label(temperature, systemImage: state.symbol ?? "thermometer.medium")
                                .font(.caption)
                                .symbolRenderingMode(.multicolor)
                        }
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text("RED WARNING").font(.caption2.weight(.heavy)).tracking(0.8).foregroundStyle(Color.severeRed)
                        Text("\(state.event) Warning").font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let metric = state.metric {
                            Text(metric).font(.subheadline.weight(.medium)).foregroundStyle(state.hazard.tint)
                        }
                        if !state.series.isEmpty { HazardSeriesStrip(state: state).frame(height: 26) }
                        TimingLine(state: state)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: state.hazard.symbol)
                    .foregroundStyle(Color.severeRed)
            } compactTrailing: {
                Text(state.metricShort ?? "Red")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(state.hazard.tint)
                    .monospacedDigit()
            } minimal: {
                Image(systemName: state.hazard.symbol)
                    .foregroundStyle(Color.severeRed)
            }
            .keylineTint(Color.severeRed)
        }
    }
}

/// The Lock Screen panel (also drawn by the app's debug Lock Screen preview).
struct SevereWeatherActivityView: View {
    let attributes: SevereWeatherAttributes
    let state: SevereWeatherAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                HazardBadge(hazard: state.hazard, size: 48)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("RED WARNING")
                            .font(.caption2.weight(.heavy))
                            .tracking(0.8)
                            .foregroundStyle(Color.severeRed)
                        Text(attributes.placeName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if let temperature = state.temperature {
                            HStack(spacing: 3) {
                                if let symbol = state.symbol {
                                    Image(systemName: symbol).symbolRenderingMode(.multicolor)
                                }
                                Text(temperature)
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    Text("\(state.event) Warning")
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let metric = state.metric {
                        Text(metric)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(state.hazard.tint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else if let headline = state.headline {
                        Text(headline)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(2)
                    }
                }
            }
            if !state.series.isEmpty {
                HazardSeriesStrip(state: state).frame(height: 28)
            }
            HStack(spacing: 8) {
                Label(state.hazard.advice[0], systemImage: "checkmark.shield.fill")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                TimingLine(state: state, compact: true)
            }
            .foregroundStyle(.white.opacity(0.9))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

/// The hazard's symbol on a red disc ringed in its own colour.
struct HazardBadge: View {
    let hazard: SevereHazard
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color.severeRed, Color(red: 0.62, green: 0.06, blue: 0.08)],
                                         startPoint: .top, endPoint: .bottom))
            Circle().strokeBorder(hazard.tint.opacity(0.9), lineWidth: 2)
            Image(systemName: hazard.symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

/// The warning's next hours as bars, worst hours tallest (low
/// visibility and, for cold, low temperatures count as worse), with a
/// red line under them that fills as the warning runs (ticks by itself).
struct HazardSeriesStrip: View {
    let state: SevereWeatherAttributes.ContentState

    var body: some View {
        let heights = normalized
        let peak = heights.max() ?? 0
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(heights.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(state.hazard.tint.opacity(heights[i] >= peak - 0.001 ? 1 : 0.55))
                        .frame(height: max(3, heights[i] * 22))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            if let start = state.seriesStart {
                let end = start.addingTimeInterval(Double(state.series.count) * 3600)
                ProgressView(timerInterval: start...end, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(Color.severeRed)
                .frame(height: 3)
            }
        }
    }

    /// 0…1 per hour.
    private var normalized: [Double] {
        let values = state.series
        guard let low = values.min(), let high = values.max() else { return [] }
        switch state.hazard.series {
        case .visibility:
            // Fog: the lower the visibility the taller.
            return values.map { 1 - min($0, 5000) / 5000 }
        case .temperature:
            let span = max(high - low, 3)
            return state.hazard == .heat
                ? values.map { 0.2 + 0.8 * ($0 - low) / span }
                : values.map { 0.2 + 0.8 * (high - $0) / span }
        default:
            return high > 0 ? values.map { $0 / high } : values.map { _ in 0 }
        }
    }
}

/// "until 21:00 · 4:12:09" while in force (the countdown ticks by itself),
/// "from 14:00" before.
struct TimingLine: View {
    let state: SevereWeatherAttributes.ContentState
    var compact = false

    var body: some View {
        let zone = state.timeZone
        TimelineView(.everyMinute) { timeline in
            HStack(spacing: 4) {
                if !state.hasStarted(at: timeline.date), let onset = state.onset {
                    Text("from \(WeatherFormat.time(onset, in: zone))")
                } else if let expires = state.expires {
                    Text("until \(WeatherFormat.time(expires, in: zone))")
                    if !compact, expires > timeline.date {
                        Text(timerInterval: timeline.date...expires, countsDown: true)
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1)
        }
    }
}
