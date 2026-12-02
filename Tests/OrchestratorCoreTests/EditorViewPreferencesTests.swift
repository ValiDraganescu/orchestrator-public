import Foundation
import XCTest
@testable import OrchestratorCore

@MainActor
final class EditorViewPreferencesTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "EditorViewPreferencesTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testProseWrapsAndCodeDoesNotUntilToggled() {
        let prefs = EditorViewPreferences(defaults: defaults)
        XCTAssertTrue(prefs.wraps(path: "/r/README.md", isCode: false))
        XCTAssertTrue(prefs.wraps(path: "/r/server.log", isCode: false))
        XCTAssertTrue(prefs.wraps(path: "/r/notes", isCode: false), "no grammar: plain text")
        XCTAssertTrue(prefs.wraps(path: "/r/icon.svg", isCode: true), "SVG source wraps")
        XCTAssertFalse(prefs.wraps(path: "/r/app.js", isCode: true))
        XCTAssertFalse(prefs.wraps(path: "/r/Package.swift", isCode: true))
    }

    func testWrapIsRememberedPerFileTypeAcrossLaunches() {
        let prefs = EditorViewPreferences(defaults: defaults)
        prefs.setWraps(true, path: "/r/a/app.js")
        XCTAssertTrue(prefs.wraps(path: "/r/b/other.JS", isCode: true), "every .js follows")
        XCTAssertFalse(prefs.wraps(path: "/r/a/app.ts", isCode: true), "other types don't")
        prefs.setWraps(false, path: "/r/README.md")
        prefs.setWraps(true, path: "/r/Makefile")

        let relaunched = EditorViewPreferences(defaults: defaults)
        XCTAssertTrue(relaunched.wraps(path: "/x/y.js", isCode: true))
        XCTAssertFalse(relaunched.wraps(path: "/x/CHANGELOG.md", isCode: false))
        XCTAssertTrue(relaunched.wraps(path: "/x/makefile", isCode: true), "a name without extension is its type")
    }

    func testModeIsRememberedPerKindAndStartsInPreview() {
        let prefs = EditorViewPreferences(defaults: defaults)
        XCTAssertEqual(prefs.mode(for: .markdown), .preview)
        XCTAssertEqual(prefs.mode(for: .svg), .preview)
        prefs.setMode(.split, for: .markdown)
        prefs.setMode(.editor, for: .svg)
        let relaunched = EditorViewPreferences(defaults: defaults)
        XCTAssertEqual(relaunched.mode(for: .markdown), .split)
        XCTAssertEqual(relaunched.mode(for: .svg), .editor)
    }

    func testSplitFractionIsClampedAndRemembered() {
        let prefs = EditorViewPreferences(defaults: defaults)
        prefs.setSplitFraction(0.05)
        XCTAssertEqual(prefs.splitFraction, 0.2)
        prefs.setSplitFraction(0.62)
        XCTAssertEqual(EditorViewPreferences(defaults: defaults).splitFraction, 0.62, accuracy: 0.0001)
    }

    func testTypeLabels() {
        XCTAssertEqual(EditorViewPreferences.fileTypeLabel(for: "/a/b.JS"), ".js files")
        XCTAssertEqual(EditorViewPreferences.fileTypeLabel(for: "/a/Makefile"), "Makefile")
    }
}
