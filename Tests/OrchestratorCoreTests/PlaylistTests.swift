import XCTest
@testable import OrchestratorCore

final class PlaylistTests: XCTestCase {
    func testFilesGoLooseAndFoldersMakeNamedGroups() {
        var playlist = Playlist()
        playlist.add(files: ["/a/one.mp3"])
        playlist.add(files: ["/b/two.mp3"])
        playlist.add(folder: "/music/Aftermath", files: ["/music/Aftermath/1.mp3", "/music/Aftermath/2.mp3"])
        playlist.add(files: ["/c/three.mp3"])
        XCTAssertEqual(playlist.groups.count, 3, "loose files join the loose group at the end; after a folder a new one starts")
        XCTAssertTrue(playlist.groups[0].isLoose)
        XCTAssertEqual(playlist.groups[0].tracks.map(\.path), ["/a/one.mp3", "/b/two.mp3"])
        XCTAssertEqual(playlist.groups[1].name, "Aftermath")
        XCTAssertEqual(playlist.tracks.map(\.path).last, "/c/three.mp3")
    }

    func testAFolderAddedAgainGetsOnlyItsNewFiles() {
        var playlist = Playlist()
        playlist.add(folder: "/m", files: ["/m/1.mp3"])
        let added = playlist.add(folder: "/m", files: ["/m/1.mp3", "/m/2.mp3"])
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(playlist.groups.count, 1)
        XCTAssertEqual(playlist.groups[0].tracks.map(\.path), ["/m/1.mp3", "/m/2.mp3"])
    }

    func testRenamingAGroupChangesOnlyItsLabel() {
        var playlist = Playlist()
        playlist.add(folder: "/music/raw_dump", files: ["/music/raw_dump/1.mp3"])
        playlist.renameGroup(playlist.groups[0].id, to: "  Boss fights ")
        XCTAssertEqual(playlist.groups[0].name, "Boss fights")
        XCTAssertEqual(playlist.groups[0].folder, "/music/raw_dump")
        playlist.renameGroup(playlist.groups[0].id, to: "   ")
        XCTAssertEqual(playlist.groups[0].name, "Boss fights", "a blank name is refused")
    }

    func testNextFollowsTheListAndStopsOrWrapsAtTheEnd() {
        var playlist = Playlist()
        let ids = playlist.add(files: ["/1.mp3", "/2.mp3", "/3.mp3"])
        XCTAssertEqual(playlist.track(after: nil)?.id, ids[0])
        XCTAssertEqual(playlist.track(after: ids[0])?.id, ids[1])
        XCTAssertEqual(playlist.track(after: ids[1], offset: -1)?.id, ids[0])
        XCTAssertNil(playlist.track(after: ids[2]))
        XCTAssertNil(playlist.track(after: ids[0], offset: -1))
        playlist.repeatMode = .all
        XCTAssertEqual(playlist.track(after: ids[2])?.id, ids[0])
        XCTAssertEqual(playlist.track(after: ids[0], offset: -1)?.id, ids[2])
    }

    func testShufflePlaysEveryTrackOnceStartingWithTheCurrent() {
        var playlist = Playlist()
        let ids = playlist.add(files: (1...20).map { "/\($0).mp3" })
        playlist.setShuffle(true, first: ids[7])
        XCTAssertEqual(playlist.shuffleOrder.first, ids[7])
        XCTAssertEqual(Set(playlist.shuffleOrder), Set(ids))
        var seen: [UUID] = [ids[7]]
        while let next = playlist.track(after: seen.last) { seen.append(next.id) }
        XCTAssertEqual(seen.count, 20, "each once, then the end")
        let added = playlist.add(files: ["/new.mp3"])
        XCTAssertEqual(playlist.shuffleOrder.last, added[0], "new tracks join the shuffle")
    }

    func testRemovingDropsEmptyGroupsAndTheCurrentTrack() {
        var playlist = Playlist()
        let ids = playlist.add(folder: "/m", files: ["/m/1.mp3", "/m/2.mp3"])
        playlist.setShuffle(true)
        playlist.currentTrackID = ids[0]
        playlist.removeTracks([ids[0]])
        XCTAssertNil(playlist.currentTrackID)
        XCTAssertEqual(playlist.shuffleOrder, [ids[1]])
        playlist.removeTracks([ids[1]])
        XCTAssertTrue(playlist.groups.isEmpty)
    }

    func testFileRoundTripsAndMovesAnUnreadableFileAside() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PlaylistTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = PlaylistFile(url: dir.appendingPathComponent("playlist.json"))
        var playlist = Playlist()
        playlist.add(folder: "/m", files: ["/m/1.mp3"])
        playlist.repeatMode = .one
        try file.save(playlist)
        XCTAssertEqual(file.load(), playlist)

        try Data("{ not json".utf8).write(to: file.url)
        XCTAssertEqual(file.load(), Playlist())
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("playlist.unreadable-") }, "kept, never deleted: \(names)")
    }

    func testDecodingIsTolerant() throws {
        let playlist = try JSONDecoder().decode(Playlist.self, from: Data(#"{"repeatMode":"sometimes","groups":[]}"#.utf8))
        XCTAssertEqual(playlist.repeatMode, .off)
    }

    func testAFoldedGroupStaysFoldedAndOldFilesOpenEveryGroup() throws {
        let old = #"{"groups":[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","folder":"/m","name":"m","tracks":[]}]}"#
        var playlist = try JSONDecoder().decode(Playlist.self, from: Data(old.utf8))
        XCTAssertEqual(playlist.groups.count, 1, "a group saved before folding existed still loads")
        XCTAssertFalse(playlist.groups[0].isCollapsed)
        playlist.setCollapsed(playlist.groups[0].id, true)
        let reloaded = try JSONDecoder().decode(Playlist.self, from: JSONEncoder().encode(playlist))
        XCTAssertTrue(reloaded.groups[0].isCollapsed)
    }
}
