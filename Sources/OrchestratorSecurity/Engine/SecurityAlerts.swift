import Foundation

// The alert rules (spec §10) as pure functions over a finding, its record
// and the settings. The engine persists what was sent (`alerts_sent`) and
// hands the sink what `decide` says is new.

public enum SecurityAlerts {
    /// The loudest level this finding earns, nil when it earns none:
    /// - phone: KEV, in a project (`phoneAlarmOnKEV`);
    /// - notification: at or above `notificationMinimum`, in a project;
    /// - badge: at or above `badgeMinimum`, anywhere.
    /// Unscored records count as `unscoredTreatedAs`. A `possible`
    /// (name-only) match never pages: at most a badge. Ignored and closed
    /// findings earn nothing.
    public static func level(finding: Finding, cve: CVESummary?, settings: SecuritySettings) -> SecurityAlertLevel? {
        guard finding.status == .open || finding.status == .fixing else { return nil }
        let severity = settings.effectiveSeverity(cve?.severity)
        let inProject = finding.scope.projectID != nil
        // A distro package with no fixed version yet: nothing to do but wait
        // for the distro (most are Debian "postponed" / "unimportant"), so
        // it never interrupts.
        if finding.possible || (finding.ecosystem.isDistro && finding.noFix) {
            return severity >= settings.badgeMinimum ? .badge : nil
        }
        if inProject, settings.phoneAlarmOnKEV, cve?.isKEV == true { return .phone }
        if inProject, severity >= settings.notificationMinimum { return .notification }
        if severity >= settings.badgeMinimum { return .badge }
        return nil
    }

    /// A CVE published more than `staleAfter` before the finding was first
    /// seen is old news found by a scan, not a new vulnerability: unless it
    /// is KEV it goes into the project's digest instead of its own alert.
    public static let staleAfter: TimeInterval = 7 * 86_400

    public static func isOldNews(finding: Finding, cve: CVESummary?) -> Bool {
        guard cve?.isKEV != true else { return false }
        guard let published = cve?.publishedAt else { return true }
        return finding.firstSeenAt.timeIntervalSince(published) > staleAfter
    }

    /// The level to deliver now, given what was already sent for this
    /// `(project, vuln)`: nil when nothing is louder than what went out
    /// before (so one alert per level, and an escalation, e.g. KEV added
    /// later, alerts again at the new level). `badge` is never delivered.
    public static func decide(level: SecurityAlertLevel?, alreadySent: Set<SecurityAlertLevel>) -> SecurityAlertLevel? {
        guard let level, level > .badge else { return nil }
        if alreadySent.contains(where: { $0 >= level }) { return nil }
        return level
    }
}
