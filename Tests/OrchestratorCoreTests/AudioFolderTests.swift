import XCTest
@testable import OrchestratorCore

final class AudioFolderTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AudioFolderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub.mp3"), withIntermediateDirectories: true)
        for name in ["b_2.mp3", "B_1.wav", "a.flac", "notes.txt", "cover.png"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

    func testTracksAreTheFoldersAudioFilesInTreeOrder() {
        XCTAssertEqual(AudioFolder.tracks(inFolderOf: path("a.flac")), [path("a.flac"), path("B_1.wav"), path("b_2.mp3")],
                       "audio only, case-insensitive by name, folders named like audio left out")
    }

    func testNextAndPreviousStopAtTheEnds() {
        XCTAssertEqual(AudioFolder.track(after: path("a.flac")), path("B_1.wav"))
        XCTAssertEqual(AudioFolder.track(after: path("B_1.wav")), path("b_2.mp3"))
        XCTAssertNil(AudioFolder.track(after: path("b_2.mp3")), "no wrap at the end")
        XCTAssertEqual(AudioFolder.track(after: path("b_2.mp3"), offset: -1), path("B_1.wav"))
        XCTAssertNil(AudioFolder.track(after: path("a.flac"), offset: -1))
        XCTAssertNil(AudioFolder.track(after: path("notes.txt")), "not a track")
    }

    func testFoldersUnderGroupsEachFolderThatHoldsAudio() throws {
        let music = folder.appendingPathComponent("Music")
        try FileManager.default.createDirectory(at: music.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        try Data().write(to: music.appendingPathComponent("song.mp3"))
        try Data().write(to: music.appendingPathComponent(".hidden/secret.mp3"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("empty"), withIntermediateDirectories: true)
        let groups = AudioFolder.folders(under: folder.path)
        XCTAssertEqual(groups.map(\.folder), [folder.path, music.path], "the folder first, then subfolders with audio; hidden and empty ones skipped")
        XCTAssertEqual(groups.last?.tracks, [music.appendingPathComponent("song.mp3").path])
    }

    func testVideoJoinsThePlaylistsFolderGroupsButNotTheViewersFolderQueue() throws {
        try Data().write(to: folder.appendingPathComponent("clip.mp4"))
        XCTAssertFalse(AudioFolder.tracks(inFolderOf: path("a.flac")).contains(path("clip.mp4")),
                       "the viewer's auto-advance stays on audio: a video opens in its own player")
        XCTAssertEqual(AudioFolder.folders(under: folder.path).first?.tracks,
                       [path("a.flac"), path("B_1.wav"), path("b_2.mp3"), path("clip.mp4")])
    }
}
