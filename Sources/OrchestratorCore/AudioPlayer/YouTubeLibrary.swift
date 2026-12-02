import AVFoundation
import Foundation

/// Which files on disk are downloads of a given YouTube video, so the
/// browser extension's MP3 / MP4 pill can say a video is already in the
/// library. `YouTubeDownload` runs yt-dlp with `--embed-metadata`, which
/// writes the video's watch link into the file (MP3: ID3 `TXXX` `purl` and
/// `comment`; MP4: `©cmt`); a tag whose whole value is a YouTube video link
/// names the video. Descriptions that merely mention links don't count.
///
/// Each file's video id is read once (AVFoundation, off the main actor) and
/// kept while its size and modification date stay the same.
public actor YouTubeLibrary {
    public static let shared = YouTubeLibrary()

    public struct Match: Equatable, Sendable {
        public let path: String
        public let isVideo: Bool
    }

    private struct Stamp: Equatable {
        let size: Int
        let modified: Date
    }

    private var cache: [String: (stamp: Stamp, id: String?)] = [:]

    public init() {}

    /// The files among `paths`, and the playable files directly inside
    /// `folders`, that are downloads of `videoID`.
    public func matches(videoID: String, paths: [String], folders: [String]) async -> [Match] {
        var candidates: [String] = []
        var seen = Set<String>()
        for path in paths + folders.flatMap({ AudioFolder.tracks(in: $0, video: true) }) where seen.insert(path).inserted {
            candidates.append(path)
        }
        var out: [Match] = []
        for path in candidates {
            guard await id(of: path) == videoID else { continue }
            out.append(Match(path: path, isVideo: FileKind.of(path: path) == .video))
        }
        return out
    }

    /// The video id a file's tags link to, nil when none (or it's gone).
    func id(of path: String) async -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date else {
            cache[path] = nil
            return nil
        }
        let stamp = Stamp(size: size, modified: modified)
        if let hit = cache[path], hit.stamp == stamp { return hit.id }
        let id = await Self.readID(URL(fileURLWithPath: path))
        cache[path] = (stamp, id)
        return id
    }

    static func readID(_ url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return nil }
        for item in items {
            guard let value = try? await item.load(.stringValue), let id = videoID(inTag: value) else { continue }
            return id
        }
        return nil
    }

    /// The video id when the tag's whole value is one YouTube video link.
    public static func videoID(inTag value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace) else { return nil }
        return YouTubeDownload.videoURL(from: trimmed)
            .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value }
    }
}
