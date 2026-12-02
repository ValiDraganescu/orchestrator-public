import XCTest
@testable import OrchestratorCore

/// Tests for `ClaudeTerminal.encodeProjectPath` — the reverse-engineered
/// mirror of Claude Code's `~/.claude/projects/<dir>/` naming. Claude folds
/// the path separators `/`, `.`, AND `_` to `-`, while preserving case and
/// digits (verified against a live `~/.claude/projects` listing on macOS).
/// Getting this wrong points `--resume` resolution and the `/rename`
/// transcript watcher at a non-existent file — silently, with no error.
final class EncodeProjectPathTests: XCTestCase {

    func testFoldsSlashesToDashes() {
        XCTAssertEqual(
            ClaudeTerminal.encodeProjectPath("/Users/me/git/dev/orchestrator"),
            "-Users-me-git-dev-orchestrator"
        )
    }

    func testFoldsUnderscoreToDash() {
        // Regression: `bookings_api` lands on disk as
        // `…-bookings-api`. Keeping the `_` broke the rename
        // mirror for every underscore-containing project.
        XCTAssertEqual(
            ClaudeTerminal.encodeProjectPath("/Users/me/git/acme/bookings_api"),
            "-Users-me-git-acme-bookings-api"
        )
    }

    func testFoldsDotsToDash() {
        XCTAssertEqual(
            ClaudeTerminal.encodeProjectPath("/Users/me/git/some.dotted.dir"),
            "-Users-me-git-some-dotted-dir"
        )
    }

    func testPreservesCaseAndDigits() {
        // Claude does NOT lowercase: `SecondMe`, `ValentineOS`, `claude2`
        // all keep their case/digits on disk.
        XCTAssertEqual(
            ClaudeTerminal.encodeProjectPath("/Users/me/git/dev/SecondMe2"),
            "-Users-me-git-dev-SecondMe2"
        )
    }

    func testStripsTrailingSlash() {
        XCTAssertEqual(
            ClaudeTerminal.encodeProjectPath("/Users/me/git/proj/"),
            "-Users-me-git-proj"
        )
    }

    func testMixedSeparators() {
        XCTAssertEqual(
            ClaudeTerminal.encodeProjectPath("/Users/me/git/acme/foo_bar.baz"),
            "-Users-me-git-acme-foo-bar-baz"
        )
    }
}
