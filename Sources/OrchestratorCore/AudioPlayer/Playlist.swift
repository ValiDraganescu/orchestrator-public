import Foundation

/// One file in the audio player's playlist, with the tags last read from it
/// (so the list shows them before the files are opened again).
public struct PlaylistTrack: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var path: String
    public var title: String?
    public var artist: String?
    public var album: String?
    public var duration: Double?

    public init(id: UUID = UUID(), path: String) {
        self.id = id
        self.path = path
    }

    /// The title tag, else the file name without its extension.
    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }
}

/// Tracks added together. A group made from a folder carries its name (a
/// rename changes only the playlist's label, never the folder); files added
/// on their own sit in a loose group, listed without a header.
public struct PlaylistGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The folder the tracks came from; nil for a loose group.
    public var folder: String?
    public var name: String
    public var tracks: [PlaylistTrack]
    /// Folded to its header in the playlist (kept, so it stays folded).
    public var isCollapsed = false

    public init(id: UUID = UUID(), folder: String?, name: String, tracks: [PlaylistTrack]) {
        self.id = id
        self.folder = folder
        self.name = name
        self.tracks = tracks
    }

    private enum CodingKeys: String, CodingKey { case id, folder, name, tracks, isCollapsed }

    /// `isCollapsed` is newer than the file format: missing means open.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        folder = try container.decodeIfPresent(String.self, forKey: .folder)
        name = try container.decode(String.self, forKey: .name)
        tracks = try container.decode([PlaylistTrack].self, forKey: .tracks)
        isCollapsed = try container.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
    }

    public var isLoose: Bool { folder == nil }
}

/// What a track's end does: stop at the end of the playlist, go round it,
/// or play the same track again.
public enum PlaylistRepeat: String, Codable, Sendable, CaseIterable {
    case off, all, one

    public var next: PlaylistRepeat {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// The audio player's playlist (the Audio tab): groups of tracks, the
/// current one, shuffle and repeat. Kept in `<App Support>/audio-player/
/// playlist.json` (`PlaylistFile`).
public struct Playlist: Codable, Equatable, Sendable {
    public var groups: [PlaylistGroup] = []
    public var currentTrackID: UUID?
    public var shuffle = false
    public var repeatMode: PlaylistRepeat = .off
    /// The play order while shuffling: every track once, drawn when shuffle
    /// is turned on (the current track first), new tracks appended in a
    /// random order.
    public var shuffleOrder: [UUID] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case groups, currentTrackID, shuffle, repeatMode, shuffleOrder
    }

    /// Tolerant: a missing or unknown value takes its default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        groups = (try? container.decodeIfPresent([PlaylistGroup].self, forKey: .groups)) ?? []
        currentTrackID = try? container.decodeIfPresent(UUID.self, forKey: .currentTrackID)
        shuffle = (try? container.decodeIfPresent(Bool.self, forKey: .shuffle)) ?? false
        repeatMode = (try? container.decodeIfPresent(PlaylistRepeat.self, forKey: .repeatMode)) ?? .off
        shuffleOrder = (try? container.decodeIfPresent([UUID].self, forKey: .shuffleOrder)) ?? []
    }

    // MARK: Reading

    /// Every track, in list order.
    public var tracks: [PlaylistTrack] { groups.flatMap(\.tracks) }

    public func track(_ id: UUID?) -> PlaylistTrack? {
        guard let id else { return nil }
        for group in groups { if let track = group.tracks.first(where: { $0.id == id }) { return track } }
        return nil
    }

    public var currentTrack: PlaylistTrack? { track(currentTrackID) }

    /// The order tracks play in: the shuffle order while shuffling, else
    /// the list's.
    public var playOrder: [UUID] {
        shuffle ? shuffleOrder : tracks.map(\.id)
    }

    /// The track `offset` places from `id` in the play order (the first or
    /// last when `id` is nil or gone). Past either end: round to the other
    /// with repeat all, else nil. Repeat one doesn't change what Next does.
    public func track(after id: UUID?, offset: Int = 1) -> PlaylistTrack? {
        let order = playOrder
        guard !order.isEmpty else { return nil }
        guard let id, let index = order.firstIndex(of: id) else {
            return track(offset >= 0 ? order.first : order.last)
        }
        var next = index + offset
        if !order.indices.contains(next) {
            guard repeatMode == .all else { return nil }
            next = ((next % order.count) + order.count) % order.count
        }
        return track(order[next])
    }

    // MARK: Adding

    /// Adds files on their own to the loose group at the end (a new one when
    /// the last group is a folder's). Returns the new tracks' ids.
    @discardableResult
    public mutating func add(files: [String]) -> [UUID] {
        guard !files.isEmpty else { return [] }
        let tracks = files.map { PlaylistTrack(path: $0) }
        if let last = groups.indices.last, groups[last].isLoose {
            groups[last].tracks += tracks
        } else {
            groups.append(PlaylistGroup(folder: nil, name: "", tracks: tracks))
        }
        appendToShuffle(tracks.map(\.id))
        return tracks.map(\.id)
    }

    /// Adds a folder's tracks as a group named after it; a folder already in
    /// the playlist gets only the files it doesn't have yet. Returns the new
    /// tracks' ids.
    @discardableResult
    public mutating func add(folder: String, files: [String]) -> [UUID] {
        if let index = groups.firstIndex(where: { $0.folder == folder }) {
            let have = Set(groups[index].tracks.map(\.path))
            let tracks = files.filter { !have.contains($0) }.map { PlaylistTrack(path: $0) }
            groups[index].tracks += tracks
            appendToShuffle(tracks.map(\.id))
            return tracks.map(\.id)
        }
        guard !files.isEmpty else { return [] }
        let tracks = files.map { PlaylistTrack(path: $0) }
        groups.append(PlaylistGroup(folder: folder, name: (folder as NSString).lastPathComponent, tracks: tracks))
        appendToShuffle(tracks.map(\.id))
        return tracks.map(\.id)
    }

    // MARK: Editing

    public mutating func setCollapsed(_ id: UUID, _ collapsed: Bool) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].isCollapsed = collapsed
    }

    public mutating func renameGroup(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].name = trimmed
    }

    /// Removes tracks; a group left empty goes too.
    public mutating func removeTracks(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for index in groups.indices { groups[index].tracks.removeAll { ids.contains($0.id) } }
        groups.removeAll { $0.tracks.isEmpty }
        pruneAfterRemoval()
    }

    public mutating func removeGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
        pruneAfterRemoval()
    }

    public mutating func removeAll() {
        groups = []
        shuffleOrder = []
        currentTrackID = nil
    }

    /// Removes the tracks whose file is gone; returns how many.
    @discardableResult
    public mutating func removeMissing(exists: (String) -> Bool) -> Int {
        let missing = Set(tracks.filter { !exists($0.path) }.map(\.id))
        removeTracks(missing)
        return missing.count
    }

    public mutating func moveTracks(inGroup id: UUID, from source: IndexSet, to destination: Int) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].tracks.move(fromOffsets: source, toOffset: destination)
    }

    public mutating func moveGroups(from source: IndexSet, to destination: Int) {
        groups.move(fromOffsets: source, toOffset: destination)
    }

    /// Sorts a group's tracks by file name (tree order).
    public mutating func sortGroup(_ id: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].tracks.sort {
            ($0.path as NSString).lastPathComponent.localizedCaseInsensitiveCompare(($1.path as NSString).lastPathComponent) == .orderedAscending
        }
    }

    /// Fills in a track's tags (`MediaDetails`, read off-main).
    public mutating func setTags(_ id: UUID, title: String?, artist: String?, album: String?, duration: Double?) {
        for g in groups.indices {
            guard let t = groups[g].tracks.firstIndex(where: { $0.id == id }) else { continue }
            groups[g].tracks[t].title = title
            groups[g].tracks[t].artist = artist
            groups[g].tracks[t].album = album
            groups[g].tracks[t].duration = duration
            return
        }
    }

    // MARK: Shuffle

    /// Turns shuffle on (a fresh order, `first` leading it) or off.
    public mutating func setShuffle(_ on: Bool, first: UUID? = nil) {
        shuffle = on
        guard on else { return }
        var order = tracks.map(\.id).shuffled()
        if let first, let index = order.firstIndex(of: first) {
            order.remove(at: index)
            order.insert(first, at: 0)
        }
        shuffleOrder = order
    }

    private mutating func appendToShuffle(_ ids: [UUID]) {
        guard shuffle else { return }
        shuffleOrder += ids.shuffled()
    }

    private mutating func pruneAfterRemoval() {
        let ids = Set(tracks.map(\.id))
        shuffleOrder.removeAll { !ids.contains($0) }
        if let currentTrackID, !ids.contains(currentTrackID) { self.currentTrackID = nil }
    }
}
