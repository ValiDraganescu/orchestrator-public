import XCTest
@testable import OrchestratorCore

/// The pause tap must only fire for apps that answer the media key — a
/// tap with no such app playing makes macOS launch Music (2026-09-28).
final class OtherAudioPauserTests: XCTestCase {
    func testKnownPlayersAndTheirWebAppsQualify() {
        XCTAssertTrue(OtherAudioPauser.isMediaKeyPlayer("com.apple.Music"))
        XCTAssertTrue(OtherAudioPauser.isMediaKeyPlayer("com.spotify.client"))
        XCTAssertTrue(OtherAudioPauser.isMediaKeyPlayer("com.google.Chrome"))
        XCTAssertTrue(OtherAudioPauser.isMediaKeyPlayer("com.google.Chrome.app.agimnkijcaahngcdmfeangaknmldooml"))
        XCTAssertTrue(OtherAudioPauser.isMediaKeyPlayer("com.apple.Safari.WebApp.1234"))
    }

    func testOtherAudioProducersDoNotQualify() {
        XCTAssertFalse(OtherAudioPauser.isMediaKeyPlayer("com.microsoft.teams2"))
        XCTAssertFalse(OtherAudioPauser.isMediaKeyPlayer("com.orchestrator.Orchestrator"))
        XCTAssertFalse(OtherAudioPauser.isMediaKeyPlayer("com.apple.WebKit.GPU"))
        // Prefix match is per dotted component, not raw string prefix.
        XCTAssertFalse(OtherAudioPauser.isMediaKeyPlayer("com.apple.MusicRecognition"))
        XCTAssertFalse(OtherAudioPauser.isMediaKeyPlayer("com.apple.TVRemote"))
    }
}
