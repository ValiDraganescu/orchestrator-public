import Foundation
import OrchestratorShared

/// Where the audio player's playlist lives: `<App Support>/audio-player/
/// playlist.json`, written atomically. A file that can't be read is moved
/// aside (`playlist.unreadable-<date>.json`, never deleted) and the player
/// starts empty.
public struct PlaylistFile: Sendable {
    public let url: URL

    public init(url: URL = PlaylistFile.defaultURL()) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.homeDirectoryForCurrentUser
        return base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("audio-player", isDirectory: true)
            .appendingPathComponent("playlist.json")
    }

    public func load() -> Playlist {
        guard let data = try? Data(contentsOf: url) else { return Playlist() }
        if let playlist = try? JSONDecoder().decode(Playlist.self, from: data) { return playlist }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let aside = url.deletingLastPathComponent().appendingPathComponent("playlist.unreadable-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        return Playlist()
    }

    public func save(_ playlist: Playlist) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(playlist).write(to: url, options: .atomic)
    }
}
