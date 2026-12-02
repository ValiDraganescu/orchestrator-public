import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// The playlist: each folder's group under its header (name, track count,
/// total time; renamed in place, collapsible), files added on their own
/// without one; click a header (or its chevron) to fold the group, which
/// stays folded across launches (`PlaylistGroup.isCollapsed`); a filter
/// opens the groups it matches. Double-click or Return plays a track; ⌫ removes the
/// selected ones; drag to reorder inside a group (not while filtering).
struct PlaylistView: View {
    @ObservedObject var store: AudioPlaylistStore
    @ObservedObject var playback: MediaPlayback
    let filter: String

    @State private var selection: Set<UUID> = []
    @State private var renaming: UUID?
    @State private var draftName = ""
    @FocusState private var renameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ColumnHeader()
            list
        }
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(store.playlist.groups) { group in
                let tracks = visibleTracks(group)
                if !tracks.isEmpty || filter.isEmpty {
                    if group.isLoose {
                        Section { rows(group, tracks) }
                    } else {
                        Section {
                            if isOpen(group) { rows(group, tracks) }
                        } header: {
                            header(group)
                        }
                    }
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: UUID.self) { ids in
            trackMenu(ids)
        } primaryAction: { ids in
            if let id = firstInOrder(ids) { store.play(id) }
        }
        .onDeleteCommand { remove(selection) }
    }

    // MARK: Rows

    @ViewBuilder
    private func rows(_ group: PlaylistGroup, _ tracks: [PlaylistTrack]) -> some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            TrackRow(track: track, number: index + 1, state: state(of: track)) { store.play(track.id) }
                .tag(track.id)
        }
        .onMove(perform: filter.isEmpty ? { from, to in store.update { $0.moveTracks(inGroup: group.id, from: from, to: to) } } : nil)
    }

    private func state(of track: PlaylistTrack) -> TrackRow.State {
        guard store.drivesPlayer, store.playlist.currentTrackID == track.id else { return .idle }
        return playback.isPlaying ? .playing : .paused
    }

    private func visibleTracks(_ group: PlaylistGroup) -> [PlaylistTrack] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return group.tracks }
        if group.name.localizedCaseInsensitiveContains(query) { return group.tracks }
        return group.tracks.filter { track in
            [track.displayTitle, track.artist ?? "", track.album ?? "", (track.path as NSString).lastPathComponent]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    /// Filtering opens every group with a match.
    private func isOpen(_ group: PlaylistGroup) -> Bool {
        !filter.isEmpty || !group.isCollapsed
    }

    private func toggle(_ group: PlaylistGroup) {
        store.update { $0.setCollapsed(group.id, !group.isCollapsed) }
    }

    private func setAllCollapsed(_ collapsed: Bool) {
        store.update { playlist in
            for group in playlist.groups where !group.isLoose { playlist.setCollapsed(group.id, collapsed) }
        }
    }

    // MARK: Group header

    /// An album-style header: chevron, the folder's name large, its size,
    /// and Play on the right.
    @ViewBuilder
    private func header(_ group: PlaylistGroup) -> some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Button { toggle(group) } label: {
                Image(systemName: "chevron.right")
                    .scaledFont(.system(size: 10, weight: .bold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .rotationEffect(.degrees(isOpen(group) ? 90 : 0))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!filter.isEmpty)
            .help(isOpen(group) ? "Collapse" : "Expand")
            if renaming == group.id {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.plain)
                    .scaledFont(.system(size: 15, weight: .bold))
                    .focused($renameFocused)
                    .onSubmit { commitRename(group.id) }
                    .onExitCommand { renaming = nil }
                    .onChange(of: renameFocused) { _, focused in if !focused { commitRename(group.id) } }
                    .frame(maxWidth: 320)
            } else {
                Text(group.name)
                    .scaledFont(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .onTapGesture(count: 2) { beginRename(group) }
                    .help(group.folder.map { "\($0)\nDouble-click to rename (in the playlist only)" } ?? "")
            }
            Text(groupSummary(group))
                .scaledFont(.system(size: 12).monospacedDigit())
                .foregroundStyle(AppShellTokens.secondaryInk)
            Spacer(minLength: 0)
            Button {
                if let first = group.tracks.first { store.play(first.id) }
            } label: {
                Image(systemName: "play.circle.fill")
                    .scaledFont(.system(size: 18))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .help("Play \(group.name)")
        }
        .padding(.top, AppShellTokens.paddingM)
        .padding(.bottom, AppShellTokens.paddingXS)
        .contentShape(Rectangle())
        .onTapGesture { if filter.isEmpty, renaming != group.id { toggle(group) } }
        .contextMenu { groupMenu(group) }
    }

    private func groupSummary(_ group: PlaylistGroup) -> String {
        let count = group.tracks.count == 1 ? "1 song" : "\(group.tracks.count) songs"
        let total = group.tracks.compactMap(\.duration).reduce(0, +)
        return total > 0 ? "\(count) · \(MediaDetails.time(total))" : count
    }

    @ViewBuilder
    private func groupMenu(_ group: PlaylistGroup) -> some View {
        Button("Play") { if let first = group.tracks.first { store.play(first.id) } }
        Button("Rename…") { beginRename(group) }
        Button("Sort by File Name") { store.update { $0.sortGroup(group.id) } }
        Divider()
        Button(group.isCollapsed ? "Expand" : "Collapse") { toggle(group) }
        Button("Collapse All") { setAllCollapsed(true) }
        Button("Expand All") { setAllCollapsed(false) }
        Divider()
        Button("Move Up") { moveGroup(group.id, by: -1) }
            .disabled(store.playlist.groups.first?.id == group.id)
        Button("Move Down") { moveGroup(group.id, by: 1) }
            .disabled(store.playlist.groups.last?.id == group.id)
        if let folder = group.folder {
            Divider()
            Button("Reveal Folder in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)])
            }
            Button("Add New Files from Folder") { store.add(paths: [folder], play: false) }
        }
        Divider()
        Button("Remove from Playlist") { store.update { $0.removeGroup(group.id) } }
    }

    private func beginRename(_ group: PlaylistGroup) {
        draftName = group.name
        renaming = group.id
        renameFocused = true
    }

    private func commitRename(_ id: UUID) {
        guard renaming == id else { return }
        store.update { $0.renameGroup(id, to: draftName) }
        renaming = nil
    }

    private func moveGroup(_ id: UUID, by offset: Int) {
        guard let index = store.playlist.groups.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard store.playlist.groups.indices.contains(target) else { return }
        store.update { $0.moveGroups(from: IndexSet(integer: index), to: offset > 0 ? target + 1 : target) }
    }

    // MARK: Track menu

    @ViewBuilder
    private func trackMenu(_ ids: Set<UUID>) -> some View {
        let tracks = store.playlist.tracks.filter { ids.contains($0.id) }
        if !tracks.isEmpty {
            Button("Play") { if let id = firstInOrder(ids) { store.play(id) } }
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(tracks.map { URL(fileURLWithPath: $0.path) })
            }
            Button(tracks.count == 1 ? "Copy Path" : "Copy \(tracks.count) Paths") {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(tracks.map(\.path).joined(separator: "\n"), forType: .string)
            }
            Divider()
            Button(tracks.count == 1 ? "Remove from Playlist" : "Remove \(tracks.count) Tracks from Playlist") { remove(ids) }
        }
    }

    private func firstInOrder(_ ids: Set<UUID>) -> UUID? {
        store.playlist.tracks.first { ids.contains($0.id) }?.id
    }

    private func remove(_ ids: Set<UUID>) {
        store.update { $0.removeTracks(ids) }
        selection.subtract(ids)
    }
}

/// The columns over the list: #, Title, Artist, Time (`PlaylistColumns`).
private struct ColumnHeader: View {
    var body: some View {
        HStack(spacing: PlaylistColumns.spacing) {
            Text("#").frame(width: PlaylistColumns.number, alignment: .trailing)
            Text("Title").frame(maxWidth: .infinity, alignment: .leading)
            Text("Artist").frame(width: PlaylistColumns.artist, alignment: .leading)
            Image(systemName: "clock").frame(width: PlaylistColumns.time, alignment: .trailing)
        }
        .scaledFont(.system(size: 11, weight: .medium))
        .foregroundStyle(AppShellTokens.secondaryInk)
        // The inset list's own row insets (measured: 18pt in front, 32pt
        // behind), so the columns line up with the rows.
        .padding(.leading, 18)
        .padding(.trailing, 32)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }
}

enum PlaylistColumns {
    static let number: CGFloat = 28
    static let artist: CGFloat = 220
    static let time: CGFloat = 56
    static let spacing: CGFloat = 12
}

/// One song, as in Music's song list: its number (a play button under the
/// pointer, a speaker while it plays), the title (a film glyph for a video),
/// the artist and the length; the playing one in the accent colour, a file
/// that's gone struck through.
private struct TrackRow: View {
    enum State { case idle, playing, paused }

    let track: PlaylistTrack
    let number: Int
    let state: State
    let play: () -> Void
    @SwiftUI.State private var hovering = false

    var body: some View {
        let missing = !FileManager.default.fileExists(atPath: track.path)
        let current = state != .idle
        HStack(spacing: PlaylistColumns.spacing) {
            leading
                .frame(width: PlaylistColumns.number, alignment: .trailing)
            HStack(spacing: 6) {
                if FileKind.of(path: track.path) == .video {
                    Image(systemName: "film")
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .help("A video: its picture shows above the playlist")
                }
                Text(track.displayTitle)
                    .scaledFont(.system(size: 12.5, weight: current ? .semibold : .regular))
                    .foregroundStyle(current ? AppShellTokens.selectedInk : missing ? AppShellTokens.secondaryInk : Color.primary)
                    .strikethrough(missing)
                    .lineLimit(1)
                if missing {
                    Text("Missing")
                        .scaledFont(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(track.artist ?? "")
                .scaledFont(.system(size: 12.5))
                .foregroundStyle(current ? Color.accentColor.opacity(0.85) : Color.secondary)
                .lineLimit(1)
                .frame(width: PlaylistColumns.artist, alignment: .leading)
            Text(track.duration.map(MediaDetails.time) ?? "")
                .scaledFont(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: PlaylistColumns.time, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(track.path)
    }

    @ViewBuilder
    private var leading: some View {
        if hovering, state != .playing {
            Button(action: play) {
                Image(systemName: "play.fill")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(Color.primary)
            }
            .buttonStyle(.plain)
            .help("Play")
        } else {
            switch state {
            case .playing:
                Image(systemName: "speaker.wave.2.fill")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
            case .paused:
                Image(systemName: "speaker.fill")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
            case .idle:
                Text("\(number)")
                    .scaledFont(.system(size: 12).monospacedDigit())
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
    }
}
