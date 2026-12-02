import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OrchestratorCore
import OrchestratorUI

/// The Audio tab, laid out like Apple Music: the Now Playing header
/// (`NowPlayingBar`) over the playlist (`PlaylistView`) under a title row
/// with the track count, search, Downloads (YouTube, Safari-style), Add and
/// the playlist's upkeep. A video track shows its picture between the two, in a
/// split you can drag. Drop files or folders from Finder anywhere on it to
/// add them.
struct AudioPlayerScreen: View {
    @ObservedObject private var nowPlaying = AudioNowPlaying.shared
    @ObservedObject private var playback = AudioNowPlaying.shared.playback
    @ObservedObject private var store = AudioPlaylistStore.shared
    /// Not observed here: only the Downloads button follows the jobs, so a
    /// download's progress never re-renders the playlist.
    private let downloads = YouTubeDownloads.shared
    @State private var filter = ""
    @State private var confirmClear = false
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            NowPlayingBar(nowPlaying: nowPlaying, playback: playback, store: store)
            let showsVideo = playback.url.map { FileKind.of(path: $0.path) == .video } ?? false
            if nowPlaying.showsVisualizer, !showsVideo {
                AudioVisualizer(style: nowPlaying.visualizerStyle, isPlaying: playback.isPlaying) {
                    nowPlaying.visualizerStyle = nowPlaying.visualizerStyle.next
                }
                .frame(height: 96)
                .padding(.horizontal, 28)
                .padding(.bottom, AppShellTokens.paddingL)
                .help("\(nowPlaying.visualizerStyle.label): click for \(nowPlaying.visualizerStyle.next.label)")
            }
            if showsVideo {
                VSplitView {
                    PlayerVideoView(player: playback.player)
                        .frame(minHeight: 160, idealHeight: 360)
                    playlistArea
                        .frame(minHeight: 120)
                }
            } else {
                playlistArea
            }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: AppShellTokens.radiusCard)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let paths = urls.filter(\.isFileURL).map(\.path)
            guard !paths.isEmpty else { return false }
            store.add(paths: paths, play: false)
            return true
        } isTargeted: { dropTargeted = $0 }
        .confirmationDialog("Clear the playlist?", isPresented: $confirmClear) {
            Button("Clear Playlist", role: .destructive) { store.update { $0.removeAll() } }
        } message: {
            Text("Removes every track from the playlist. The files stay where they are.")
        }
    }

    private var playlistArea: some View {
        VStack(spacing: 0) {
            toolbar
            Group {
                if store.playlist.groups.isEmpty {
                EmptyState(
                    icon: "music.note.list",
                    iconSize: 40,
                    iconColor: Color.secondary.opacity(0.45),
                    title: "No Music Yet",
                    message: "Drop audio or video files or folders here, use Add, download from YouTube, or right-click files in a project › Add to Audio Player."
                )
                } else {
                    PlaylistView(store: store, playback: playback, filter: filter)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The list is content: a rounded sheet under the glass title row.
            .contentSheet()
            .padding([.horizontal, .bottom], AppShellTokens.paddingM)
            // The playlist scrolls under the floating dock.
            .scrollsUnderFloatingBars()
        }
    }

    /// "Playlist" and its size on the left; search, Downloads, Add and ⋯
    /// on the right.
    private var toolbar: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                Text("Playlist")
                    .scaledFont(.system(size: 20, weight: .bold))
                Text(summary)
                    .scaledFont(.system(size: 12).monospacedDigit())
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer(minLength: 0)
            // Downloads and Add are glass buttons; one container lets the
            // two blend as one material.
            GlassBarRow(spacing: AppShellTokens.paddingS) {
                SearchBar(placeholder: "Search", text: $filter)
                    .frame(width: 200)
                DownloadsButton(downloads: downloads, store: store)
                Menu {
                    Button("Add Files and Folders…", action: addFiles)
                    Divider()
                    Button("Remove Missing Files") {
                        store.update { $0.removeMissing { FileManager.default.fileExists(atPath: $0) } }
                    }
                    Button("Clear Playlist…") { confirmClear = true }
                        .disabled(store.playlist.groups.isEmpty)
                } label: {
                    Image(systemName: "plus")
                        .scaledFont(.system(size: 13, weight: .medium))
                } primaryAction: {
                    addFiles()
                }
                .menuStyle(.button)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .fixedSize()
                .help("Add files or folders (hold for more)")
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, AppShellTokens.paddingS)
        .padding(.bottom, AppShellTokens.paddingM)
    }

    private var summary: String {
        let tracks = store.playlist.tracks
        guard !tracks.isEmpty else { return "" }
        let count = tracks.count == 1 ? "1 song" : "\(tracks.count) songs"
        let total = tracks.compactMap(\.duration).reduce(0, +)
        return total > 0 ? "\(count) · \(MediaDetails.time(total))" : count
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.audio, .movie, .folder]
        panel.prompt = "Add"
        panel.begin { response in
            guard response == .OK else { return }
            let paths = panel.urls.map(\.path)
            Task { @MainActor in AudioPlaylistStore.shared.add(paths: paths, play: false) }
        }
    }
}
