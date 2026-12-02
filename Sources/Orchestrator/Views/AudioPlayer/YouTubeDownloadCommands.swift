import Foundation
import OrchestratorCore
import OrchestratorShared

/// The browser extension's YouTube buttons (`extension/src/content/youtube.js`,
/// through `orc`'s native host): `youtube_download {url, format: audio|video}`
/// starts a job in the Audio tab's downloads (`YouTubeDownloads`, into that
/// format's folder) and answers its id; `youtube_download_status {id}` is how
/// the button follows it; `youtube_library {url}` says which of the two the
/// library already holds (`YouTubeLibrary`: the playlist's files and the two
/// download folders, matched by the watch link yt-dlp embeds in each file).
/// Installed on `ControlServer.youTubeDownloadHandler`.
@MainActor
enum YouTubeDownloadCommands {
    static let commands: Set<String> = ["youtube_download", "youtube_download_status", "youtube_library"]

    static func handle(_ req: Request) async throws -> AnyCodable {
        let downloads = YouTubeDownloads.shared
        switch req.cmd {
        case "youtube_download":
            guard let text = req.args?["url"]?.string, let url = YouTubeDownload.videoURL(from: text) else {
                throw CommandError("Not a YouTube video link.")
            }
            let format = try req.args?["format"]?.string.map { raw -> YouTubeDownload.Format in
                guard let format = YouTubeDownload.Format(rawValue: raw) else { throw CommandError("format is audio or video") }
                return format
            }
            let id = downloads.start(url, as: format)
            return AnyCodable(status(downloads.job(id), id: id))
        case "youtube_download_status":
            guard let raw = req.args?["id"]?.string, let id = UUID(uuidString: raw) else { throw CommandError("id required") }
            return AnyCodable(status(downloads.job(id), id: id))
        case "youtube_library":
            guard let text = req.args?["url"]?.string, let url = YouTubeDownload.videoURL(from: text),
                  let videoID = YouTubeLibrary.videoID(inTag: url.absoluteString) else {
                throw CommandError("Not a YouTube video link.")
            }
            return AnyCodable(await library(videoID))
        default:
            throw CommandError("Unknown command \(req.cmd)")
        }
    }

    /// `{video_id, audio?: {path, in_playlist}, video?: {path, in_playlist}}`:
    /// the files that are this video's download, a playlist track first.
    static func library(_ videoID: String) async -> [String: Any] {
        let tracks = Set(AudioPlaylistStore.shared.playlist.tracks.map(\.path))
        let folders = YouTubeDownload.Format.allCases.map { YouTubeDownloads.shared.folder($0) }
        let matches = await YouTubeLibrary.shared.matches(videoID: videoID, paths: Array(tracks).sorted(), folders: folders)
        var out: [String: Any] = ["video_id": videoID]
        for match in matches.sorted(by: { tracks.contains($0.path) && !tracks.contains($1.path) }) {
            let key = match.isVideo ? "video" : "audio"
            if out[key] == nil { out[key] = ["path": match.path, "in_playlist": tracks.contains(match.path)] }
        }
        return out
    }

    /// `{id, format, folder, state, progress?, title?, path?, error?}`;
    /// a job dismissed from the Audio tab reads `gone`.
    static func status(_ job: YouTubeDownloads.Job?, id: UUID) -> [String: Any] {
        guard let job else { return ["id": id.uuidString, "state": "gone"] }
        var out: [String: Any] = [
            "id": id.uuidString,
            "format": job.format.rawValue,
            "folder": YouTubeDownloads.shared.folder(job.format),
        ]
        if let title = job.title { out["title"] = title }
        switch job.state {
        case .starting: out["state"] = "starting"
        case .installing: out["state"] = "installing"
        case .downloading(let fraction):
            out["state"] = "downloading"
            out["progress"] = fraction
        case .converting: out["state"] = "converting"
        case .done(_, let path):
            out["state"] = "done"
            out["path"] = path
        case .failed(let message):
            out["state"] = "failed"
            out["error"] = message
        }
        return out
    }
}
