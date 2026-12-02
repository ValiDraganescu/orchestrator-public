import Foundation

/// The first prompt of an Upgrade with agent terminal, and the same text
/// copied for an agent working elsewhere (Copy for agent): move one or more
/// outdated dependencies of the main branch to their newest stable release,
/// in a fresh worktree forked from main, and open a pull request back.
/// Pure text, like `FixBrief`.
public enum UpgradeBrief {
    /// `upgrade-next-15.5.0`, or `upgrade-deps-<n>` for several packages.
    public static func worktreeDirectoryName(_ packages: [OutdatedPackage]) -> String {
        if packages.count == 1, let p = packages.first {
            let name = p.name.split(separator: "/").last.map(String.init) ?? p.name
            return "upgrade-\(FixBrief.sanitize(name))-\(FixBrief.sanitize(p.latest))"
        }
        return "upgrade-deps-\(packages.count)"
    }

    /// The terminal's title: `upgrade next → 15.5.0` / `upgrade 7 dependencies`.
    public static func title(_ packages: [OutdatedPackage]) -> String {
        if packages.count == 1, let p = packages.first { return "upgrade \(p.name) → \(p.latest)" }
        return "upgrade \(packages.count) dependencies"
    }

    /// `target` is `FixBrief.Target`: `.pullRequest` when the app made the
    /// worktree, `.newWorktree` when the text is copied.
    public static func text(packages: [OutdatedPackage], target: FixBrief.Target) -> String {
        let ref = target.mainRef
        var lines: [String] = []
        let what = packages.count == 1 ? "one dependency" : "\(packages.count) dependencies"
        switch target {
        case .pullRequest(let branch, let remote):
            lines.append("Upgrade \(what) of `\(branch)` to the newest stable release. You are in a fresh worktree forked from `\(ref)`; \(remote == nil ? "commit there, the operator merges it" : "the change goes back through a pull request").")
        case .newWorktree:
            lines.append("Upgrade \(what) of the main branch to the newest stable release. Do not change your current checkout: first create a fresh worktree forked from `\(ref)` (the `create_worktree` MCP tool with base `\(ref)`, after `git fetch`) and do all of this there; the change goes back through a pull request.")
        case .currentBranch:
            lines.append("Upgrade \(what) on this branch to the newest stable release.")
        }
        lines.append("")
        lines.append("Outdated on `\(ref)` (installed → newest stable, from the package registry):")
        for p in packages {
            var line = "- `\(p.name)` (\(p.ecosystem.rawValue)) \(p.installed) → \(p.latest), a \(p.kind.label) upgrade"
            if let moved = p.movedTo { line += "; the new major is the module `\(moved)` (change the import paths)" }
            line += "; in \(p.sources.map { "`\($0)`" }.joined(separator: ", "))"
            if p.openFindings > 0 { line += "; the installed version has \(p.openFindings) known vulnerabilit\(p.openFindings == 1 ? "y" : "ies")" }
            lines.append(line)
        }
        lines.append("")
        lines.append("What to do:")
        var steps: [String] = []
        steps.append("Before each upgrade, call the `cve_check_package` MCP tool with the new version; if it has a known vulnerability, pick the newest version without one and say so.")
        steps.append("Bump each package in its manifest (not by hand in the lockfile) and run the project's install so every lockfile listed records the new version.")
        if packages.contains(where: { $0.kind == .major }) {
            steps.append("For a major upgrade, read the package's changelog / migration guide for every major in between and change the code it breaks. Keep the change to what the upgrade needs.")
        }
        steps.append("Build and run the tests. A package whose upgrade breaks something you cannot fix cleanly is left at its version: revert just that one and report why, rather than holding back the rest.")
        steps.append("Commit, one commit per package or group that belongs together, with messages naming the versions.")
        switch target {
        case .currentBranch:
            steps.append("Call `cve_check_changes` with base `\(ref)` and confirm the upgrades bring in no known vulnerability.")
        case .pullRequest(let branch, let remote), .newWorktree(let branch, let remote):
            steps.append("Call `cve_check_changes` with base `\(ref)` and head `HEAD`: confirm the upgrades bring in no known vulnerability.")
            if let remote {
                steps.append("Push this branch (`git push -u \(remote) HEAD`; never push to `\(branch)` itself, never force-push) and open a pull request into `\(branch)` (`gh pr create --base \(branch) --title \"chore(deps): \(packages.count == 1 ? "upgrade \(packages[0].name) to \(packages[0].latest)" : "upgrade \(packages.count) dependencies")\"`) whose body lists each package, from → to, what changed in the code for it, and how you tested it.")
            } else {
                steps.append("This repository has no remote, so there is nothing to push: report the commits.")
            }
        }
        lines += FixBrief.numbered(steps)
        lines.append("")
        lines.append("The Outdated view clears on its own once the merged change reaches `\(ref)` and CVE Watch rescans it. Never downgrade a package or force a version the registry does not have.")
        return lines.joined(separator: "\n")
    }
}
