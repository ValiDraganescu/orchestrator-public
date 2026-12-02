import Foundation

/// `PullRequestStateChecking` over the user's `gh` login: `gh pr view
/// <url> --json state`. Located like every other tool (`ToolRunner`), plus
/// `~/bin` and the per-user Nix profile, where `gh` often lives.
public struct GitHubPullRequestStates: PullRequestStateChecking {
    let runner: ToolRunner

    public init(runner: ToolRunner? = nil) {
        if let runner {
            self.runner = runner
        } else {
            var r = MainBranch.gitRunner()
            let home = NSHomeDirectory()
            r.searchPaths = ["\(home)/bin", "/etc/profiles/per-user/\(NSUserName())/bin"] + r.searchPaths
            self.runner = r
        }
    }

    public func state(url: String) async -> PullRequestState? {
        guard let gh = runner.locate("gh"),
              let out = try? await runner.run(gh, ["pr", "view", url, "--json", "state", "--jq", ".state"], label: "gh-pr-state", timeout: 30),
              out.ok else { return nil }
        return Self.parse(out.text)
    }

    /// `OPEN` / `MERGED` / `CLOSED` (gh's spelling).
    static func parse(_ text: String) -> PullRequestState? {
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "OPEN": return .open
        case "MERGED": return .merged
        case "CLOSED": return .closed
        default: return nil
        }
    }
}
