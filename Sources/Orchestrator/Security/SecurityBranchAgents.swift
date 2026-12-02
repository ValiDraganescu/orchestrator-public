import Foundation
import OrchestratorCore
import OrchestratorSecurity

/// The agents working in one checkout, and the channel messages CVE Watch
/// sends them: a short notice when their branch starts bringing in a
/// known vulnerability (automatic), the full "fix it on this branch" brief
/// when the operator presses Send to agent.
@MainActor
enum SecurityBranchAgents {
    /// The app's control server (set once it starts), the channel's sender.
    static weak var control: ControlServer?
    static weak var terminals: TerminalStore?

    static let senderLabel = "cve-watch"

    /// Claude / Grok terminals of the project whose checkout is `path`: a
    /// worktree's agents by their `worktreePath`, the main checkout's by
    /// having none.
    static func agents(projectID: UUID, checkout path: String) -> [TerminalSession] {
        guard let root = terminals?.findRoot(projectID) else { return [] }
        let main = normalize(root.cwd)
        return root.claudeAgents.filter { normalize($0.worktreePath ?? main) == path }
    }

    /// Hands `text` to one agent's channel. False when it is gone.
    @discardableResult
    static func send(_ text: String, type: String, to session: UUID, projectID: UUID) -> Bool {
        control?.deliverFromApp(projectID: projectID, to: session, fromLabel: senderLabel, type: type, content: text) != nil
    }

    /// The automatic notice for what a lockfile change newly brings in.
    static func notice(_ alert: BranchAlert) -> String {
        var lines = ["CVE Watch: the dependency changes on this branch (against \(alert.delta.mainRef)) bring in \(alert.new.count == 1 ? "a known vulnerability" : "\(alert.new.count) known vulnerabilities"):"]
        for f in alert.new.prefix(8) {
            let cve = f.cveID.flatMap { alert.cves[$0] }
            var line = "- `\(f.package)` \(f.installed) (\(f.ecosystem.rawValue), \(f.source)): \(f.cveID ?? f.vulnID)"
            if cve?.isKEV == true { line += ", known exploited (KEV)" }
            if let sev = cve?.severity { line += ", \(sev.label)" }
            line += f.fixed.map { "; fixed in \($0)" } ?? "; no fixed version published"
            lines.append(line)
        }
        if alert.new.count > 8 { lines.append("- and \(alert.new.count - 8) more") }
        lines.append("")
        lines.append("Before this branch merges, move to a fixed version (or another version / package), then confirm with `cve_project_findings` (its `branch.introduced` list) or `cve_check_changes` with base `\(alert.delta.mainRef)`. If you are in the middle of something else, finish it first; the operator can also send you the full brief.")
        return lines.joined(separator: "\n")
    }

    static func normalize(_ path: String) -> String {
        let standardized = ((path as NSString).expandingTildeInPath as NSString).standardizingPath
        return standardized.count > 1 && standardized.hasSuffix("/") ? String(standardized.dropLast()) : standardized
    }
}
