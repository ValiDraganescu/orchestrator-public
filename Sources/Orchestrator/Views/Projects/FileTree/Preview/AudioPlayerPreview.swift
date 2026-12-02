import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// The file viewer's audio player: the file's artwork and tags, its
/// waveform as the scrubber (click or drag to seek, hover for the time),
/// and the transport: loop, back 10s, play/pause, forward 10s, speed and
/// volume. Space plays and pauses, ← / → skip 5s once the player has the
/// focus (click it). It shows the app's one audio player
/// (`AudioNowPlaying`): leaving the file keeps it playing, selecting
/// another audio file takes it over (and plays it, with Autoplay on), and
/// Auto-advance moves on to the next track in the folder, the open file
/// following.
struct AudioPlayerPreview: View {
    let url: URL
    let version: Int
    let details: MediaDetails?

    @ObservedObject private var nowPlaying = AudioNowPlaying.shared
    @ObservedObject private var playback = AudioNowPlaying.shared.playback
    @Environment(\.followAudioTrack) private var follow
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: AppShellTokens.paddingXL) {
            Spacer(minLength: 0)
            heading
            VStack(spacing: AppShellTokens.paddingS) {
                TrackWaveform(url: url, version: version, playback: playback)
                    .frame(height: 76)
                PlaybackTimes(playback: playback, clock: playback.clock)
            }
            transport
            options
            if playback.failed {
                Text("This file can't be played.")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, AppShellTokens.paddingXXL)
        .padding(.vertical, AppShellTokens.paddingXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onTapGesture { focused = true }
        .onKeyPress(.space) { playback.togglePlay(); return .handled }
        .onKeyPress(.leftArrow) { playback.skip(-5); return .handled }
        .onKeyPress(.rightArrow) { playback.skip(5); return .handled }
        .onAppear { nowPlaying.open(url, autoplay: nowPlaying.autoplays, follow: follow) }
        .onChange(of: url) { _, url in
            nowPlaying.open(url, autoplay: nowPlaying.autoplays, follow: follow)
        }
        .onChange(of: version) { _, _ in nowPlaying.reload(url) }
    }

    private var heading: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            AudioArtwork(data: details?.artwork)
                .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 3) {
                Text(details?.title ?? url.deletingPathExtension().lastPathComponent)
                    .scaledFont(.system(size: 17, weight: .semibold))
                    .lineLimit(2)
                if let byline = [details?.artist, details?.album].compactMap({ $0 }).joined(separator: " — ").nilIfEmpty {
                    Text(byline)
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                }
                if let details, !details.summary.isEmpty {
                    Text(details.summary)
                        .scaledFont(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var transport: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            Toggle(isOn: $playback.loops) {
                Image(systemName: "repeat")
                    .scaledFont(.system(size: 12, weight: .medium))
            }
            .toggleStyle(.button)
            .buttonStyle(.plain)
            .foregroundStyle(playback.loops ? Color.accentColor : Color.secondary)
            .help(playback.loops ? "Loop: on" : "Loop: off")

            SpeedMenu(rate: $playback.rate)

            Spacer(minLength: 0)

            transportButton("backward.end.fill", size: 13, help: "Previous Track") { nowPlaying.previous() }
            transportButton("gobackward.10", size: 17, help: "Back 10 Seconds") { playback.skip(-10) }
            Button { playback.togglePlay() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .scaledFont(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Color.accentColor))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(playback.failed)
            .help(playback.isPlaying ? "Pause (Space)" : "Play (Space)")
            transportButton("goforward.10", size: 17, help: "Forward 10 Seconds") { playback.skip(10) }
            transportButton("forward.end.fill", size: 13, help: "Next Track in This Folder") { nowPlaying.step(1) }

            Spacer(minLength: 0)

            VolumeControl(volume: $playback.volume)
        }
    }

    /// Autoplay and Auto-advance, kept for every later file.
    private var options: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            Toggle(isOn: $nowPlaying.autoplays) {
                Text("Autoplay").scaledFont(.system(size: 11))
            }
            .help("Play an audio file as soon as it's selected")
            Toggle(isOn: $nowPlaying.autoAdvances) {
                Text("Auto-advance").scaledFont(.system(size: 11))
            }
            .help("When a track ends, play the next audio file in its folder")
            Spacer(minLength: 0)
            Button("Add to Playlist") { AudioPlaylistStore.shared.add(paths: [url.path], play: false) }
                .buttonStyle(.link)
                .scaledFont(.system(size: 11))
                .help("Add this file to the Audio tab's playlist")
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .foregroundStyle(AppShellTokens.secondaryInk)
    }

    private func transportButton(_ symbol: String, size: CGFloat, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: size))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(playback.failed)
        .help(help)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
