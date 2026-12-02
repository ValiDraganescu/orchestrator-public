import Foundation
import XCTest
@testable import OrchestratorCore

/// The doctor: report building (counts + the one-line message), the
/// registry's `run(only:)` filter, the Markdown rendering and the pure
/// parsers of tool output. No check here touches the machine.
final class DoctorTests: XCTestCase {

    private func result(_ id: String, _ status: DoctorStatus, name: String? = nil, group: String = "Command-line tools",
                        impact: String? = nil, fix: String? = nil, neededBy: [String] = []) -> DoctorCheckResult {
        DoctorCheckResult(id: id, group: group, name: name ?? id, status: status, detail: "detail of \(id)",
                          impact: impact, fix: fix, neededBy: neededBy)
    }

    // MARK: Report building

    func testReportCountsAndOkFlag() {
        let report = DoctorReport.build(results: [
            result("a", .ok), result("b", .ok), result("c", .attention), result("d", .missing), result("e", .off),
        ], ranAt: Date())
        XCTAssertEqual(report.summary.ok, 2)
        XCTAssertEqual(report.summary.attention, 1)
        XCTAssertEqual(report.summary.missing, 1)
        XCTAssertEqual(report.summary.off, 1)
        XCTAssertFalse(report.ok, "a missing check fails the report")
        XCTAssertEqual(report.checks.count, 5)
    }

    func testAttentionAloneKeepsTheReportOk() {
        let report = DoctorReport.build(results: [result("a", .ok), result("b", .attention)], ranAt: Date())
        XCTAssertTrue(report.ok)
    }

    func testMessageForNoProblems() {
        let report = DoctorReport.build(results: [result("a", .ok), result("b", .ok), result("c", .off)], ranAt: Date())
        XCTAssertEqual(report.message, "Everything the app needs is installed and working (2 checks ok, 1 optional integration off).")
        let noOff = DoctorReport.build(results: [result("a", .ok)], ranAt: Date())
        XCTAssertEqual(noOff.message, "Everything the app needs is installed and working (1 checks ok).")
    }

    func testMessageForOneProblem() {
        let missing = DoctorReport.build(results: [
            result("a", .ok), result("jq", .missing, impact: "Bash denylist hook fails open"),
        ], ranAt: Date())
        XCTAssertEqual(missing.message, "1 missing: jq (Bash denylist hook fails open).")
        let attention = DoctorReport.build(results: [result("a", .ok), result("mlx-audio venv", .attention)], ranAt: Date())
        XCTAssertEqual(attention.message, "1 needs attention: mlx-audio venv.")
    }

    func testMessageForManyProblems() {
        let report = DoctorReport.build(results: [
            result("jq", .missing, impact: "Bash denylist hook fails open"),
            result("Microphone", .missing),
            result("mlx-audio venv", .attention),
            result("X (OAuth)", .attention),
            result("Browser extension", .attention),
            result("git", .ok),
        ], ranAt: Date())
        XCTAssertEqual(report.message,
                       "2 missing: jq (Bash denylist hook fails open); Microphone. 3 need attention: mlx-audio venv, X (OAuth), Browser extension.")
    }

    func testReportEncodesWithSnakeCaseKeys() throws {
        let report = DoctorReport.build(results: [result("cli.gh", .ok, neededBy: ["pull-requests"])], ranAt: Date())
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        let json = try XCTUnwrap(String(data: encoder.encode(report), encoding: .utf8))
        for key in ["\"ok\"", "\"summary\"", "\"message\"", "\"checks\"", "\"ran_at\"", "\"duration_ms\"", "\"needed_by\"", "\"group\""] {
            XCTAssertTrue(json.contains(key), "missing \(key) in \(json)")
        }
    }

    // MARK: Registry

    func testRunOnlyFiltersByFeatureAndKeepsRegistrationOrder() async {
        let registry = DoctorRegistry()
        await registry.register([
            DoctorCheck(id: "one", group: .cli, name: "one", neededBy: ["pull-requests"]) { $0.ok("1") },
            DoctorCheck(id: "two", group: .cli, name: "two", neededBy: ["agents"]) { $0.missing("2") },
            DoctorCheck(id: "three", group: .system, name: "three", neededBy: ["pull-requests", "agents"]) { $0.attention("3") },
        ])
        let all = await registry.run()
        XCTAssertEqual(all.checks.map(\.id), ["one", "two", "three"])
        XCTAssertFalse(all.ok)
        let prs = await registry.run(only: "pull-requests")
        XCTAssertEqual(prs.checks.map(\.id), ["one", "three"])
        XCTAssertTrue(prs.ok)
        let cached = await registry.cached
        XCTAssertEqual(cached?.checks.map(\.id), ["one", "three"], "the last run is the cached report")
        let none = await registry.run(only: "nothing-needs-this")
        XCTAssertEqual(none.checks.count, 0)
        XCTAssertEqual(none.message, "No checks ran.")
    }

    func testRegisterReplacesACheckWithTheSameId() async {
        let registry = DoctorRegistry()
        await registry.register(DoctorCheck(id: "x", group: .cli, name: "x") { $0.ok("first") })
        await registry.register(DoctorCheck(id: "x", group: .cli, name: "x") { $0.ok("second") })
        let report = await registry.run()
        XCTAssertEqual(report.checks.map(\.detail), ["second"])
    }

    func testBuilderFillsIdentityAndGroupName() async {
        let check = DoctorCheck(id: "cli.gh", group: .cli, name: "gh", neededBy: ["pull-requests"]) { c in
            c.missing("not found", impact: "no PRs", fix: "nix profile install nixpkgs#gh")
        }
        let r = await check.run()
        XCTAssertEqual(r.id, "cli.gh")
        XCTAssertEqual(r.group, "Command-line tools")
        XCTAssertEqual(r.name, "gh")
        XCTAssertEqual(r.neededBy, ["pull-requests"])
        XCTAssertEqual(r.status, .missing)
        XCTAssertEqual(r.impact, "no PRs")
        XCTAssertEqual(r.fix, "nix profile install nixpkgs#gh")
    }

    func testCatalogueHasEveryGroupAndUniqueIds() {
        let checks = DoctorChecks.all(host: DoctorHost())
        let ids = checks.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate check ids: \(ids)")
        // CVE Watch registers its own group from `OrchestratorSecurity` (`SecurityDoctorChecks`).
        for group in DoctorGroup.allCases where group != .security {
            XCTAssertTrue(checks.contains { $0.group == group.rawValue }, "no check in group \(group.rawValue)")
        }
        XCTAssertTrue(ids.contains("cli.gh"))
        XCTAssertTrue(checks.first { $0.id == "cli.gh" }!.neededBy.contains("pull-requests"))
    }

    // MARK: Markdown

    func testMarkdownGroupsInFirstSeenOrder() {
        let report = DoctorReport.build(results: [
            result("git", .ok, group: "Command-line tools"),
            result("Microphone", .ok, group: "Permissions and local services"),
            result("gh", .attention, group: "Command-line tools", impact: "a | b", fix: "gh auth login"),
        ], ranAt: Date(timeIntervalSince1970: 1_800_000_000))
        let md = DoctorReportMarkdown.render(report)
        let cli = md.range(of: "## Command-line tools")!.lowerBound
        let sys = md.range(of: "## Permissions and local services")!.lowerBound
        XCTAssertLessThan(cli, sys)
        XCTAssertTrue(md.contains("| attention | gh | detail of gh | a \\| b | gh auth login |"))
        XCTAssertTrue(md.hasPrefix("# Orchestrator doctor · 2027-01-15T08:00:00Z"))
    }

    // MARK: Parsers

    func testVersionParser() {
        XCTAssertEqual(DoctorParsers.version(in: "git version 2.50.1"), "2.50.1")
        XCTAssertEqual(DoctorParsers.version(in: "gh version 2.88.1 (2026-03-12)"), "2.88.1")
        XCTAssertEqual(DoctorParsers.version(in: "jq-1.7.1"), "1.7.1")
        XCTAssertEqual(DoctorParsers.version(in: "v24.13.1"), "24.13.1")
        XCTAssertEqual(DoctorParsers.version(in: "2.1.14 (Claude Code)"), "2.1.14")
        XCTAssertEqual(DoctorParsers.version(in: "v2.10.0 h1:abc"), "2.10.0")
        XCTAssertEqual(DoctorParsers.version(in: "nginx version: nginx/1.27.0"), "1.27.0")
        XCTAssertEqual(DoctorParsers.version(in: "10.12"), "10.12")
        XCTAssertNil(DoctorParsers.version(in: "no digits here"))
    }

    func testGhAuthStatusLoggedIn() {
        let fixture = """
        github.com
          ✓ Logged in to github.com account ValiDraganescu (keyring)
          - Active account: true
          - Git operations protocol: ssh
          - Token: gho_************************************
          - Token scopes: 'admin:public_key', 'gist', 'read:org', 'repo'
        """
        let auth = DoctorParsers.ghAuthStatus(fixture)
        XCTAssertTrue(auth.loggedIn)
        XCTAssertEqual(auth.host, "github.com")
        XCTAssertEqual(auth.account, "ValiDraganescu")
        XCTAssertEqual(auth.tokenSource, "keyring")
        XCTAssertEqual(auth.gitProtocol, "ssh")
        XCTAssertEqual(auth.scopes, ["admin:public_key", "gist", "read:org", "repo"])
    }

    func testGhAuthStatusTwoHostsKeepsTheFirstLoggedIn() {
        let fixture = """
        github.com
          ✗ Failed to log in to github.com account old (keyring)
          - Active account: false
          - The token in keyring is invalid.
          ✓ Logged in to github.com account fresh (GH_TOKEN)
          - Active account: true
          - Git operations protocol: https
          - Token: ghp_****
          - Token scopes: 'repo'
        ghe.example.com
          ✓ Logged in to ghe.example.com account other (keyring)
          - Token scopes: 'gist'
        """
        let auth = DoctorParsers.ghAuthStatus(fixture)
        XCTAssertTrue(auth.loggedIn)
        XCTAssertEqual(auth.account, "fresh")
        XCTAssertEqual(auth.tokenSource, "GH_TOKEN")
        XCTAssertEqual(auth.gitProtocol, "https")
        XCTAssertEqual(auth.scopes, ["repo"])
    }

    func testGhAuthStatusLoggedOut() {
        let auth = DoctorParsers.ghAuthStatus("You are not logged into any GitHub hosts. To log in, run: gh auth login\n")
        XCTAssertFalse(auth.loggedIn)
        XCTAssertNil(auth.account)
        XCTAssertTrue(auth.scopes.isEmpty)
        let invalid = DoctorParsers.ghAuthStatus("""
        github.com
          ✗ Failed to log in to github.com account someone (keyring)
          - Active account: true
          - The token in keyring is invalid.
        """)
        XCTAssertFalse(invalid.loggedIn)
        XCTAssertEqual(invalid.host, "github.com")
    }

    func testPgrepAndProxyProbes() {
        XCTAssertEqual(DoctorParsers.pids("1028\n2044\n"), [1028, 2044])
        XCTAssertEqual(DoctorParsers.pids("1028 caddy\n"), [1028])
        XCTAssertEqual(DoctorParsers.pids(""), [])
        XCTAssertEqual(DoctorParsers.proxyVersion("v2.10.0 h1:ZgLvj8/N1DXWTHnw6Yaz7LCTMjgE4jJ3cVJWQbd+NoA="), "2.10.0")
    }

    func testNvmDefaultAlias() {
        XCTAssertEqual(DoctorParsers.nvmDefaultVersion("24.13.1\n"), "24.13.1")
        XCTAssertEqual(DoctorParsers.nvmDefaultVersion("v22.1.0"), "22.1.0")
        XCTAssertNil(DoctorParsers.nvmDefaultVersion("lts/*"))
        XCTAssertNil(DoctorParsers.nvmDefaultVersion("node"))
    }
}

/// Opt-in: `ORC_DOCTOR_LIVE=1 swift test --filter DoctorLiveTests` runs the
/// real catalogue on this machine and prints the Markdown report, for
/// eyeballing the wording of every check.
final class DoctorLiveTests: XCTestCase {
}
