import AppKit
import Foundation
import OrchestratorCore

/// The Audio tab's playlist (`Playlist`, Core) and the queue it hands the
/// app's one player (`AudioNowPlaying`): Next / Previous and a track's end
/// follow the play order (shuffle, repeat all / one), skipping files that
/// are gone. Saved to `PlaylistFile` half a second after each change.
@MainActor
final class AudioPlaylistStore: ObservableObject {
    static let shared = AudioPlaylistStore()

    @Published private(set) var playlist: Playlist
    /// The player is playing from the playlist (its queue is current), so
    /// the current track's row shows it.
    @Published private(set) var drivesPlayer = false

    private let file: PlaylistFile
    private var saveTask: Task<Void, Never>?
    private var tagsTask: Task<Void, Never>?

    init(file: PlaylistFile = PlaylistFile()) {
        self.file = file
        playlist = file.load()
        readMissingTags()
        // A change still waiting out the save delay is written at once.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    func update(_ change: (inout Playlist) -> Void) {
        var copy = playlist
        change(&copy)
        guard copy != playlist else { return }
        playlist = copy
        scheduleSave()
    }

    // MARK: Adding

    /// Files and folders from the file tree, Finder or Add Files…: each
    /// folder that holds audio (the picked ones and those under them)
    /// becomes a group named after it; files picked on their own go loose.
    /// With `play`, the first of them starts.
    func add(paths: [String], play: Bool) {
        Task {
            let batches = await Task.detached(priority: .userInitiated) { Self.collect(paths) }.value
            var first: UUID?
            update { playlist in
                for batch in batches {
                    let ids = batch.folder.map { playlist.add(folder: $0, files: batch.files) } ?? playlist.add(files: batch.files)
                    if first == nil { first = ids.first }
                }
            }
            readMissingTags()
            guard play else { return }
            // Everything was already there: play the first of it.
            let start = first ?? batches.first?.files.first.flatMap { path in playlist.tracks.first { $0.path == path }?.id }
            if let start { self.play(start) }
        }
    }

    /// A YouTube download finished: into its folder's group (made when the
    /// playlist has none). Returns the track's id.
    @discardableResult
    func addDownloaded(_ path: String, folder: String) -> UUID? {
        var id: UUID?
        update { id = $0.add(folder: folder, files: [path]).first }
        readMissingTags()
        return id ?? playlist.tracks.first { $0.path == path }?.id
    }

    /// Which groups `paths` make, in order (off the main actor: a folder is
    /// walked).
    nonisolated private static func collect(_ paths: [String]) -> [(folder: String?, files: [String])] {
        var batches: [(folder: String?, files: [String])] = []
        for path in paths {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                batches += AudioFolder.folders(under: path).map { (folder: Optional($0.folder), files: $0.tracks) }
            } else if FileKind.of(path: path).isPlayable {
                if let last = batches.indices.last, batches[last].folder == nil {
                    batches[last].files.append(path)
                } else {
                    batches.append((folder: nil, files: [path]))
                }
            }
        }
        return batches
    }

    // MARK: Playing

    func play(_ id: UUID) {
        guard let track = playlist.track(id) else { return }
        update { $0.currentTrackID = id }
        AudioNowPlaying.shared.play(URL(fileURLWithPath: track.path), queue: queue)
        drivesPlayer = true
    }

    /// Play with nothing loaded: the current track, else the first.
    func playCurrentOrFirst() {
        if let id = playlist.currentTrack?.id ?? playlist.track(after: nil)?.id { play(id) }
    }

    private var queue: AudioQueue {
        AudioQueue(
            track: { [weak self] _, offset in self?.advance(offset) },
            atEnd: { [weak self] current in
                guard let self else { return nil }
                return playlist.repeatMode == .one ? current : advance(1)
            },
            resigned: { [weak self] in self?.drivesPlayer = false })
    }

    /// Moves the current track `offset` along the play order, past files
    /// that are gone; nil at the end.
    private func advance(_ offset: Int) -> URL? {
        var id = playlist.currentTrackID
        for _ in 0..<max(playlist.tracks.count, 1) {
            guard let next = playlist.track(after: id, offset: offset) else { return nil }
            id = next.id
            if FileManager.default.fileExists(atPath: next.path) {
                update { $0.currentTrackID = next.id }
                return URL(fileURLWithPath: next.path)
            }
        }
        return nil
    }

    func toggleShuffle() {
        update { $0.setShuffle(!$0.shuffle, first: $0.currentTrackID) }
    }

    func cycleRepeat() {
        update { $0.repeatMode = $0.repeatMode.next }
    }

    // MARK: Tags

    /// Reads title, artist, album and duration for the tracks that don't
    /// have them yet, one file at a time off the main actor.
    private func readMissingTags() {
        guard tagsTask == nil else { return }
        tagsTask = Task { [weak self] in
            while let self, let track = playlist.tracks.first(where: { $0.duration == nil && !self.unreadable.contains($0.id) }) {
                let url = URL(fileURLWithPath: track.path)
                let details = await Task.detached(priority: .utility) { await MediaDetails.load(url: url) }.value
                guard !Task.isCancelled else { break }
                if let duration = details.duration {
                    update { $0.setTags(track.id, title: details.title, artist: details.artist, album: details.album, duration: duration) }
                } else {
                    unreadable.insert(track.id)
                }
            }
            self?.tagsTask = nil
        }
    }

    /// Tracks whose file couldn't be read this launch (gone, not audio).
    private var unreadable: Set<UUID> = []

    // MARK: Saving

    private func saveNow() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        try? file.save(playlist)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let file = file
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let snapshot = self?.playlist else { return }
            await Task.detached(priority: .utility) { try? file.save(snapshot) }.value
            self?.saveTask = nil
        }
    }
}
