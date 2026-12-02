import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// A track's waveform as the scrubber, its peaks decoded off-main
/// (`AudioWaveform.peaks`: a flat line until they're ready, or for a file
/// AVFoundation can't decode).
struct TrackWaveform: View {
    let url: URL?
    var version = 0
    @ObservedObject var playback: MediaPlayback
    @State private var peaks: [Float]?

    var body: some View {
        WaveformScrubber(peaks: peaks, playback: playback, clock: playback.clock)
            .task(id: "\(url?.path ?? "")#\(version)") {
                peaks = nil
                guard let url else { return }
                let loaded = try? await Task.detached(priority: .utility) { try await AudioWaveform.peaks(url: url, buckets: 480) }.value
                guard !Task.isCancelled else { return }
                peaks = loaded ?? []
            }
    }
}

/// The waveform as a scrubber: played bars in the accent color, a hover
/// line with its time, click or drag to seek. Only this (and the times)
/// observe the clock, so playing re-renders nothing else.
struct WaveformScrubber: View {
    let peaks: [Float]?
    @ObservedObject var playback: MediaPlayback
    @ObservedObject var clock: PlaybackClock
    @State private var hover: CGFloat?

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let progress = playback.duration > 0 ? min(max(clock.time / playback.duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                WaveformBars(peaks: peaks, color: Color.secondary.opacity(0.35))
                WaveformBars(peaks: peaks, color: Color.accentColor)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: width * progress)
                    }
                if let hover {
                    Rectangle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: 1)
                        .offset(x: hover)
                    Text(MediaDetails.time(Double(hover / width) * playback.duration))
                        .scaledFont(.system(size: 10).monospacedDigit())
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(AppShellTokens.panelBackground))
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                        .fixedSize()
                        .offset(x: min(max(hover - 18, 0), width - 40), y: -geometry.size.height / 2 - 2)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase { hover = min(max(point.x, 0), width) } else { hover = nil }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        hover = min(max(value.location.x, 0), width)
                        playback.seek(to: Double(min(max(value.location.x / width, 0), 1)) * playback.duration)
                    }
            )
        }
    }
}

/// The bars themselves: one per peak, mirrored about the middle. Before
/// the peaks load (or for a file that can't be decoded), a flat line.
struct WaveformBars: View, Equatable {
    let peaks: [Float]?
    let color: Color

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            guard let peaks, !peaks.isEmpty else {
                context.fill(Path(CGRect(x: 0, y: mid - 1, width: size.width, height: 2)), with: .color(color))
                return
            }
            // About one bar per 3pt, each the loudest of the peaks it covers.
            let bars = max(1, min(peaks.count, Int(size.width / 3)))
            let step = size.width / CGFloat(bars)
            var path = Path()
            for bar in 0..<bars {
                let from = bar * peaks.count / bars
                let to = max(from + 1, (bar + 1) * peaks.count / bars)
                let peak = CGFloat(peaks[from..<to].max() ?? 0)
                let height = max(2, peak * size.height)
                path.addRoundedRect(in: CGRect(x: CGFloat(bar) * step, y: mid - height / 2, width: max(1, step - 1), height: height),
                                    cornerSize: CGSize(width: 1, height: 1))
            }
            context.fill(path, with: .color(color))
        }
    }
}

/// "1:02" and "−2:19" under the waveform; click the right one to show the
/// duration instead.
struct PlaybackTimes: View {
    @ObservedObject var playback: MediaPlayback
    @ObservedObject var clock: PlaybackClock
    @State private var showsRemaining = true

    var body: some View {
        HStack {
            Text(MediaDetails.time(clock.time))
            Spacer()
            Button {
                showsRemaining.toggle()
            } label: {
                Text(showsRemaining && playback.duration > 0
                     ? "\u{2212}" + MediaDetails.time(max(0, playback.duration - clock.time))
                     : MediaDetails.time(playback.duration))
            }
            .buttonStyle(.plain)
            .help(showsRemaining ? "Show the duration" : "Show the time left")
        }
        .scaledFont(.system(size: 11).monospacedDigit())
        .foregroundStyle(AppShellTokens.secondaryInk)
    }
}

/// 0.5× … 2×, carried from file to file.
struct SpeedMenu: View {
    @Binding var rate: Float
    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    var body: some View {
        Menu {
            ForEach(Self.rates, id: \.self) { value in
                Button {
                    rate = value
                } label: {
                    if value == rate { Label(Self.label(value), systemImage: "checkmark") } else { Text(Self.label(value)) }
                }
            }
        } label: {
            Text(Self.label(rate))
                .scaledFont(.system(size: 11, weight: .medium).monospacedDigit())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Playback Speed")
    }

    static func label(_ rate: Float) -> String {
        let text = rate == rate.rounded() ? String(Int(rate)) : String(format: "%g", rate)
        return text + "\u{00D7}"
    }
}

/// A speaker that mutes on click, and a slider.
struct VolumeControl: View {
    @Binding var volume: Float
    @State private var beforeMute: Float = 1

    var body: some View {
        HStack(spacing: AppShellTokens.paddingXS) {
            Button {
                if volume > 0 {
                    beforeMute = volume
                    volume = 0
                } else {
                    volume = beforeMute > 0 ? beforeMute : 1
                }
            } label: {
                Image(systemName: symbol)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(width: 20)
            }
            .buttonStyle(.plain)
            .help(volume > 0 ? "Mute" : "Unmute")
            Slider(value: Binding(get: { Double(volume) }, set: { volume = Float($0) }), in: 0...1)
                .controlSize(.small)
                .frame(width: 84)
        }
    }

    private var symbol: String {
        switch volume {
        case 0: return "speaker.slash.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}

/// The file's embedded cover, or a tile with a note, with Music's
/// continuous corners and a hairline edge.
struct AudioArtwork: View {
    let data: Data?
    var cornerRadius: CGFloat = 10

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if let image = ArtworkCache.image(data) {
            // Filled into the space it was given and cropped there: a 16:9
            // YouTube thumbnail becomes a square cover, never spilling out.
            Color.clear
                .overlay {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else {
            GeometryReader { geometry in
                shape
                    .fill(LinearGradient(colors: [Color(white: 0.36), Color(white: 0.22)], startPoint: .top, endPoint: .bottom))
                    .overlay(
                        Image(systemName: "music.note")
                            .scaledFont(.system(size: geometry.size.width * 0.32, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.55))
                    )
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            }
        }
    }
}

/// Decoded covers by their bytes, so a view body never decodes one twice.
@MainActor
enum ArtworkCache {
    private static let cache: NSCache<NSData, NSImage> = {
        let cache = NSCache<NSData, NSImage>()
        cache.countLimit = 32
        return cache
    }()

    static func image(_ data: Data?) -> NSImage? {
        guard let data, !data.isEmpty else { return nil }
        let key = data as NSData
        if let image = cache.object(forKey: key) { return image }
        guard let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}
