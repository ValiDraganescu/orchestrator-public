import AVFoundation
import XCTest
@testable import OrchestratorCore

final class YouTubeDownloadTests: XCTestCase {
    func testVideoLinksBecomeACleanWatchURL() {
        let clean = "https://www.youtube.com/watch?v=jNQXAC9IVRw"
        for link in [
            "https://www.youtube.com/watch?v=jNQXAC9IVRw",
            "  https://youtube.com/watch?v=jNQXAC9IVRw&list=PL123&t=42s\n",
            "https://m.youtube.com/watch?feature=share&v=jNQXAC9IVRw",
            "https://music.youtube.com/watch?v=jNQXAC9IVRw",
            "https://youtu.be/jNQXAC9IVRw?si=abc",
            "https://www.youtube.com/shorts/jNQXAC9IVRw",
            "https://www.youtube.com/live/jNQXAC9IVRw",
            "https://www.youtube-nocookie.com/embed/jNQXAC9IVRw",
        ] {
            XCTAssertEqual(YouTubeDownload.videoURL(from: link)?.absoluteString, clean, link)
        }
    }

    func testOtherLinksAreRefused() {
        for link in [
            "", "jNQXAC9IVRw", "https://www.youtube.com/playlist?list=PL123",
            "https://www.youtube.com/watch?v=short", "https://vimeo.com/12345",
            "https://evil.com/watch?v=jNQXAC9IVRw", "ftp://youtu.be/jNQXAC9IVRw",
            "https://www.youtube.com/@channel",
        ] {
            XCTAssertNil(YouTubeDownload.videoURL(from: link), link)
        }
    }

    func testStdoutLinesAreHeard() {
        XCTAssertEqual(YouTubeDownload.event(in: "orc-title Me at the zoo"), .title("Me at the zoo"))
        XCTAssertEqual(YouTubeDownload.event(in: "orc-progress  25.6%"), .progress(0.256))
        XCTAssertEqual(YouTubeDownload.event(in: "orc-progress 100.0%"), .progress(1))
        XCTAssertNil(YouTubeDownload.event(in: "orc-progress    N/A"))
        XCTAssertNil(YouTubeDownload.event(in: "/Users/me/Music/x.mp3"))
    }

    func testTheFinishedFileIsTheLastExistingPath() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("yt-\(UUID()).mp3")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let output = "orc-title x\norc-progress 100.0%\n\(file.path)\n"
        XCTAssertEqual(YouTubeDownload.finishedFile(in: output), file.path)
        XCTAssertNil(YouTubeDownload.finishedFile(in: "orc-progress 100.0%\n/nope/gone.mp3\n"))
    }

    func testTheReasonComesFromYtDlpsErrorLine() {
        let tail = "[youtube] x: Downloading webpage\nERROR: [youtube] x: Video unavailable\n"
        XCTAssertEqual(YouTubeDownload.reason(inLog: tail), "[youtube] x: Video unavailable")
        XCTAssertNil(YouTubeDownload.reason(inLog: "nothing here"))
    }

    func testArgumentsSaveAnMP3NamedAfterTheTitleInTheFolder() {
        let args = YouTubeDownload.arguments(url: URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw")!, folder: "/Users/me/Music", format: .audio)
        XCTAssertTrue(args.contains("--extract-audio"))
        XCTAssertEqual(args[args.firstIndex(of: "--audio-format")! + 1], "mp3")
        XCTAssertEqual(args[args.firstIndex(of: "-o")! + 1], "/Users/me/Music/%(title)s.%(ext)s")
        XCTAssertTrue(args.contains("--no-playlist"))
        XCTAssertEqual(args.suffix(2), ["--", "https://www.youtube.com/watch?v=jNQXAC9IVRw"])
    }

    func testVideoArgumentsMergeAnMP4AVFoundationPlays() {
        let args = YouTubeDownload.arguments(url: URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw")!, folder: "/Users/me/Movies", format: .video)
        XCTAssertFalse(args.contains("--extract-audio"))
        XCTAssertEqual(args[args.firstIndex(of: "--merge-output-format")! + 1], "mp4")
        XCTAssertTrue(args[args.firstIndex(of: "--format")! + 1].hasPrefix("bv*[vcodec^=avc1]"))
        XCTAssertEqual(args[args.firstIndex(of: "-o")! + 1], "/Users/me/Movies/%(title)s.%(ext)s")
    }

    /// `YOUTUBE_LIVE=1`: a real download (the first YouTube video, 19s),
    /// then the same one again, which yt-dlp keeps instead of overwriting.
    func testLiveDownload() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["YOUTUBE_LIVE"] == "1", "set YOUTUBE_LIVE=1")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yt-live-\(UUID())").path
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let url = try XCTUnwrap(YouTubeDownload.videoURL(from: "https://youtu.be/jNQXAC9IVRw"))
        let heard = Heard()
        let file = try await YouTubeDownload.download(url, as: .audio, to: folder) { heard.add($0) }
        XCTAssertEqual(file, (folder as NSString).appendingPathComponent("Me at the zoo.mp3"))
        XCTAssertGreaterThan(try FileManager.default.attributesOfItem(atPath: file)[.size] as? Int ?? 0, 100_000)
        XCTAssertTrue(heard.events.contains(.title("Me at the zoo")))
        let again = try await YouTubeDownload.download(url, as: .audio, to: folder) { _ in }
        XCTAssertEqual(again, file)

        let video = try await YouTubeDownload.download(url, as: .video, to: folder) { _ in }
        XCTAssertEqual(video, (folder as NSString).appendingPathComponent("Me at the zoo.mp4"))
        let tracks = try await AVURLAsset(url: URL(fileURLWithPath: video)).load(.tracks)
        XCTAssertTrue(tracks.contains { $0.mediaType == .video })
        XCTAssertTrue(tracks.contains { $0.mediaType == .audio })
    }
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [YouTubeDownload.Event] = []
    var events: [YouTubeDownload.Event] { lock.withLock { list } }
    func add(_ event: YouTubeDownload.Event) { lock.withLock { list.append(event) } }
}
