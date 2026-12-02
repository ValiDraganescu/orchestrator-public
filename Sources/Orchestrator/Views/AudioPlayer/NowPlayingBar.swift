import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// The top of the Audio tab, laid out like Apple Music's Now Playing: the
/// cover with a soft shadow on a wash of its own colours, the title and
/// artist large, the waveform scrubber between the two times, then the
/// transport centred under it (plain glyphs, play the largest) with speed,
/// the visualizer toggle and volume at the side.
///
///   ┌──────────────────────────────────────────────────────────────┐
///   │ ┌──────┐  Aftermath (1)                                       │
///   │ │ art  │  starhaser                                           │
///   │ │      │  Soundtrack · MP3 · 48 kHz                           │
///   │ └──────┘  0:22 ▁▃▅▇▅▃▁▃▅▇▇▅▃▁▁▃▅▇▅▃▁▃▅▇▇▅▃▁▁▃▅▇▅▃▁▃▅ −2:52       │
///   │                 ⤨   ⏮   ⟲   ▶   ⟳   ⏭   ⟳        1×  ▥  🔊━━━  │
///   └──────────────────────────────────────────────────────────────┘
struct NowPlayingBar: View {
    @ObservedObject var nowPlaying: AudioNowPlaying
    @ObservedObject var playback: MediaPlayback
    @ObservedObject var store: AudioPlaylistStore

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            AudioArtwork(data: nowPlaying.details?.artwork)
                .frame(width: 168, height: 168)
                .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
            VStack(alignment: .leading, spacing: 0) {
                heading
                Spacer(minLength: AppShellTokens.paddingL)
                scrubber
                transport
                    .padding(.top, AppShellTokens.paddingM)
            }
            .frame(maxWidth: .infinity, minHeight: 168, maxHeight: 168, alignment: .leading)
        }
        .padding(.horizontal, 28)
        .padding(.top, 24)
        .padding(.bottom, 22)
        .background { ArtworkWash(data: nowPlaying.details?.artwork) }
    }

    // MARK: Title

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let url = playback.url {
                Text(nowPlaying.details?.title ?? url.deletingPathExtension().lastPathComponent)
                    .scaledFont(.system(size: 24, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let artist = nowPlaying.details?.artist {
                    Text(artist)
                        .scaledFont(.system(size: 17, weight: .regular))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }
                let line = [nowPlaying.details?.album, nowPlaying.details?.summary].compactMap { $0 }.filter { !$0.isEmpty }
                if !line.isEmpty {
                    Text(line.joined(separator: " · "))
                        .scaledFont(.system(size: 11.5))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                        .help(url.path)
                }
                if playback.failed {
                    Label("This file can't be played.", systemImage: "exclamationmark.triangle.fill")
                        .scaledFont(.system(size: 11.5))
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Not Playing")
                    .scaledFont(.system(size: 24, weight: .bold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text("Pick a track below, drop files here, or add them from a project with right-click › Add to Audio Player.")
                    .scaledFont(.system(size: 12.5))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                    .lineLimit(2)
            }
        }
    }

    // MARK: Scrubber

    private var scrubber: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            ElapsedTime(clock: playback.clock)
            TrackWaveform(url: playback.url, playback: playback)
                .frame(height: 30)
                .disabled(playback.url == nil)
            RemainingTime(playback: playback, clock: playback.clock)
        }
    }

    // MARK: Transport

    /// Centred under the scrubber when there's room; else the transport
    /// first and the extras at the end; narrower still, without the
    /// 10-second skips and the speed. Never overlapping.
    private var transport: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                extras(speed: true).hidden()
                Spacer(minLength: AppShellTokens.paddingL)
                controls(skips: true)
                Spacer(minLength: AppShellTokens.paddingL)
                extras(speed: true)
            }
            HStack(spacing: 0) {
                controls(skips: true)
                Spacer(minLength: AppShellTokens.paddingL)
                extras(speed: true)
            }
            HStack(spacing: 0) {
                controls(skips: false)
                Spacer(minLength: AppShellTokens.paddingM)
                extras(speed: false)
            }
        }
    }

    /// The transport on one capsule of the system's glass (Apple Music on
    /// macOS 26); the glyphs inside stay plain (no glass on glass).
    private func controls(skips: Bool) -> some View {
        transportGlyphs(skips: skips)
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .glassCapsule()
    }

    private func transportGlyphs(skips: Bool) -> some View {
        HStack(spacing: skips ? 22 : 18) {
            toggle("shuffle", on: store.playlist.shuffle, help: store.playlist.shuffle ? "Shuffle: on" : "Shuffle: off") {
                store.toggleShuffle()
            }
            glyph("backward.fill", size: 19, help: "Previous Track") { nowPlaying.previous() }
            if skips {
                glyph("gobackward.10", size: 17, help: "Back 10 Seconds") { playback.skip(-10) }
            }
            glyph(playback.isPlaying ? "pause.fill" : "play.fill", size: 30, help: playback.isPlaying ? "Pause" : "Play", action: togglePlay)
                .frame(width: 40)
            if skips {
                glyph("goforward.10", size: 17, help: "Forward 10 Seconds") { playback.skip(10) }
            }
            glyph("forward.fill", size: 19, help: "Next Track") {
                if !nowPlaying.step(1), playback.url == nil { store.playCurrentOrFirst() }
            }
            toggle(store.playlist.repeatMode == .one ? "repeat.1" : "repeat", on: store.playlist.repeatMode != .off, help: repeatHelp) {
                store.cycleRepeat()
            }
        }
        .fixedSize()
    }

    private func extras(speed: Bool) -> some View {
        HStack(spacing: AppShellTokens.paddingL) {
            if speed { SpeedMenu(rate: $playback.rate) }
            toggle("chart.bar.xaxis", on: nowPlaying.showsVisualizer,
                   help: nowPlaying.showsVisualizer ? "Hide the Visualizer" : "Show a Visualizer (runs only while Orchestrator is in front)") {
                nowPlaying.showsVisualizer.toggle()
            }
            VolumeControl(volume: $playback.volume)
        }
        .fixedSize()
    }

    private var repeatHelp: String {
        switch store.playlist.repeatMode {
        case .off: return "Repeat: off"
        case .all: return "Repeat: the whole playlist"
        case .one: return "Repeat: this track"
        }
    }

    private func togglePlay() {
        if playback.url == nil { store.playCurrentOrFirst() } else { playback.togglePlay() }
    }

    private func glyph(_ symbol: String, size: CGFloat, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: size, weight: .medium))
                .frame(width: size + 12, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(TransportButtonStyle())
        .help(help)
    }

    /// Shuffle / repeat / visualizer: secondary when off, accent with a
    /// faint plate when on (Music's toggles).
    private func toggle(_ symbol: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? AppShellTokens.selectedInk : AppShellTokens.secondaryInk)
                .frame(width: 28, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Color.accentColor.opacity(0.16) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Transport glyphs: primary, dimmed while pressed, as in Music.
private struct TransportButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.primary.opacity(!isEnabled ? 0.3 : configuration.isPressed ? 0.45 : 0.88))
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
    }
}

/// The elapsed time, left of the scrubber.
private struct ElapsedTime: View {
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        Text(MediaDetails.time(clock.time))
            .scaledFont(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(AppShellTokens.secondaryInk)
            .frame(minWidth: 38, alignment: .trailing)
    }
}

/// The time left (click for the duration), right of the scrubber.
private struct RemainingTime: View {
    @ObservedObject var playback: MediaPlayback
    @ObservedObject var clock: PlaybackClock
    @State private var showsRemaining = true

    var body: some View {
        Button {
            showsRemaining.toggle()
        } label: {
            Text(showsRemaining && playback.duration > 0
                 ? "\u{2212}" + MediaDetails.time(max(0, playback.duration - clock.time))
                 : MediaDetails.time(playback.duration))
                .scaledFont(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(minWidth: 44, alignment: .leading)
        }
        .buttonStyle(.plain)
        .help(showsRemaining ? "Show the duration" : "Show the time left")
    }
}

/// The header's backdrop: the cover blown up and blurred into a soft wash
/// of its colours (a quiet accent gradient without one), fading into the
/// page. Drawn once per cover, never animated.
private struct ArtworkWash: View {
    let data: Data?

    var body: some View {
        ZStack {
            if let image = ArtworkCache.image(data) {
                // Sized by the header, never by the image (see AudioArtwork).
                Color.clear
                    .overlay {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .blur(radius: 70, opaque: true)
                            .saturation(1.3)
                    }
                    .opacity(0.45)
            } else {
                LinearGradient(colors: [Color.accentColor.opacity(0.14), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            // Fades into the window's ground, which the playlist sheet sits on.
            LinearGradient(colors: [.clear, Color(nsColor: .windowBackgroundColor)], startPoint: .center, endPoint: .bottom)
        }
        .clipped()
        .allowsHitTesting(false)
    }
}
