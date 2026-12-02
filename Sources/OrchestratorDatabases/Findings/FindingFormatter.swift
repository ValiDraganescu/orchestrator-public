import Foundation

/// A finding as text to paste somewhere else: Markdown, an issue, a
/// prompt for an agent, one line. Each carries the finding id (stable
/// across scans) and the SQL that re-checks it, never a fix to run.
public enum FindingFormatter {
    public static func format(_ f: DatabaseFinding, as format: FindingCopyFormat, connectionName: String) -> String {
        switch format {
        case .markdown:
            return markdown(f, connectionName: connectionName)
        case .issue:
            let body = markdown(f, connectionName: connectionName).components(separatedBy: "\n").dropFirst(2).joined(separator: "\n")
            return "Title: [db] \(f.title)\n\n\(body)\n\n\(issueFooter)"
        case .agentPrompt:
            return agentPrompt + "\n\n" + markdown(f, connectionName: connectionName)
        case .oneLine:
            return "\(f.severity.title): \(f.title) (\(f.summary)). \(f.evidence) \(f.direction)"
        }
    }

    /// Several findings in one paste (Copy all), most severe first.
    public static func formatAll(_ findings: [DatabaseFinding], as format: FindingCopyFormat,
                                 connectionName: (DatabaseFinding) -> String) -> String {
        let sorted = findings.sorted { $0.severity != $1.severity ? $0.severity < $1.severity : $0.id < $1.id }
        switch format {
        case .oneLine:
            return sorted.map { self.format($0, as: .oneLine, connectionName: connectionName($0)) }.joined(separator: "\n")
        case .agentPrompt:
            let header = sorted.count == 1 ? agentPrompt : agentPromptAll
            return header + "\n\n" + sorted.map { markdown($0, connectionName: connectionName($0)) }.joined(separator: "\n\n---\n\n")
        case .markdown, .issue:
            return sorted.map { self.format($0, as: format, connectionName: connectionName($0)) }.joined(separator: "\n\n---\n\n")
        }
    }

    public static func formatAll(_ findings: [DatabaseFinding], as format: FindingCopyFormat, connectionName: String) -> String {
        formatAll(findings, as: format, connectionName: { _ in connectionName })
    }

    static let issueFooter = "Found by Orchestrator · Databases › Findings. Re-run the SQL above to confirm before fixing."
    static let agentPrompt = "A database finding for you to fix. Confirm it first with the SQL, then propose a migration; do not run it."
    static let agentPromptAll = "Database findings for you to fix. Confirm each first with its SQL, then propose migrations; do not run them."

    static func markdown(_ f: DatabaseFinding, connectionName: String) -> String {
        var lines = [
            "### [\(f.severity.title)] \(f.title)",
            "",
            "**Database:** \(connectionName) (\(f.seenOn.joined(separator: ", ")))  ",
            "**Finding id:** `\(f.id)`",
            "",
        ]
        lines += f.stats.map { "- \($0.label): \($0.value)" }
        lines += ["", "**What we saw.** \(f.evidence)", "", "**Where to look.** \(f.direction)"]
        if !f.checkSQL.isEmpty { lines += ["", "```sql", f.checkSQL, "```"] }
        return lines.joined(separator: "\n")
    }
}
