import Foundation
import OrchestratorCore
import OrchestratorSecurity
import UserNotifications

/// Delivers the engine's alerts (spec §10). `notification` posts a Mac
/// notification (a click opens the finding through `SecurityWiring.revealFinding`,
/// routed by `AgentNotifier`, the app's one notification delegate); `phone`
/// also rings the phone through a one-off reminder a minute out (the reminder
/// store needs a due time in the future; the phone link does the rest).
/// `badge` needs nothing: badges read the store's summaries.
struct SecurityAlertDelivery: SecurityAlertSink {
    static let findingKey = "securityFindingID"
    static let projectKey = "securityProjectID"
    /// A branch alert: the checkout, and the brief its Copy action copies.
    static let branchCheckoutKey = "securityBranchCheckout"
    static let branchBriefKey = "securityBranchBrief"
    static let branchCategory = "security-branch"
    static let copyBriefAction = "security-copy-brief"
    /// A new-releases digest: the project whose Outdated view a click opens.
    static let outdatedProjectKey = "securityOutdatedProjectID"

    /// Registries published newer versions of a starred project's direct
    /// dependencies: one Mac notification per project and pass, a click
    /// opens Project ▸ Security ▸ Outdated.
    func deliverReleases(_ alert: ReleaseAlert) async {
        let packages = alert.packages
        guard let lead = packages.first else { return }
        let title = packages.count == 1
            ? "\(lead.name) \(lead.latest) is out · \(alert.project.name)"
            : "\(packages.count) dependency upgrades available · \(alert.project.name)"
        var body = packages.prefix(4).map { "\($0.name) \($0.installed) → \($0.latest) (\($0.kind.label))" }.joined(separator: ", ")
        if packages.count > 4 { body += ", and \(packages.count - 4) more" }
        body += "."
        let text = body
        let projectID = alert.project.id
        let id = "security-releases-\(projectID.uuidString)-\(packages.map { "\($0.name)@\($0.latest)" }.joined(separator: ","))"
        await MainActor.run {
            guard Bundle.main.bundleURL.pathExtension == "app" else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = text
            content.threadIdentifier = "security-releases"
            content.userInfo = [Self.outdatedProjectKey: projectID.uuidString]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    func deliver(_ alert: SecurityAlert) async {
        guard alert.level >= .notification else { return }
        let title = Self.title(alert)
        let body = Self.body(alert)
        await MainActor.run { Self.post(alert, title: title, body: body) }
        if alert.level == .phone {
            var fields = ReminderStore.Fields()
            fields.title = title
            fields.note = .some(body)
            fields.due = Date().addingTimeInterval(60)
            do {
                _ = try await ReminderStore.shared.create(fields)
            } catch {
                Log.info("security: phone alarm for \(alert.finding.vulnID) failed — \(error)")
            }
        }
    }

    /// A worktree's lockfile change brings in vulnerabilities: every agent
    /// working in that checkout gets a short channel notice, and a High /
    /// Critical / KEV one also posts a Mac notification whose "Copy brief
    /// for agent" action copies the full fix-on-this-branch brief.
    func deliverBranch(_ alert: BranchAlert) async {
        guard let projectID = alert.project?.id else { return }
        let path = alert.delta.checkoutPath
        await MainActor.run {
            let notice = SecurityBranchAgents.notice(alert)
            for agent in SecurityBranchAgents.agents(projectID: projectID, checkout: path) {
                SecurityBranchAgents.send(notice, type: "notice", to: agent.id, projectID: projectID)
            }
        }
        guard alert.notify, let lead = alert.new.first, let store = await SecurityWiring.store else { return }
        var briefs: [String] = []
        for f in alert.new.prefix(5) { briefs.append(await store.agentBrief(finding: f, branchFinding: true)) }
        let brief = briefs.joined(separator: "\n\n---\n\n")
        let cve = lead.cveID.flatMap { alert.cves[$0] }
        let where_ = alert.delta.branch ?? (path as NSString).lastPathComponent
        let title = "\(where_) brings in \(alert.new.count == 1 ? "a known vulnerability" : "\(alert.new.count) known vulnerabilities") · \(alert.project?.name ?? "")"
        var body = "\(lead.cveID ?? lead.vulnID)\(cve?.isKEV == true ? " (KEV)" : cve?.severity.map { " (\($0.label))" } ?? "") in \(lead.package) \(lead.installed)."
        body += lead.fixed.map { " Fix: \($0)." } ?? " No fix published yet."
        if alert.new.count > 1 { body += " And \(alert.new.count - 1) more." }
        await MainActor.run {
            guard Bundle.main.bundleURL.pathExtension == "app" else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = "security"
            content.categoryIdentifier = Self.branchCategory
            content.userInfo = [Self.projectKey: projectID.uuidString, Self.branchCheckoutKey: path, Self.branchBriefKey: brief]
            let id = "security-branch-\(path)-\(alert.new.map(\.id).joined(separator: ","))"
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    /// The "Copy brief for agent" action on branch notifications.
    static func registerCategories() {
        let copy = UNNotificationAction(identifier: copyBriefAction, title: "Copy brief for agent", options: [.foreground])
        let category = UNNotificationCategory(identifier: branchCategory, actions: [copy], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    static func title(_ alert: SecurityAlert) -> String {
        let project = alert.project?.name ?? "This Mac"
        if alert.alsoCount > 0 { return "\(alert.alsoCount + 1) known vulnerabilities · \(project)" }
        if alert.cve?.isKEV == true { return "Known exploited · \(project)" }
        let severity = alert.cve?.severity?.label ?? "Unscored"
        return "\(severity) vulnerability · \(project)"
    }

    static func body(_ alert: SecurityAlert) -> String {
        let f = alert.finding
        var text = "\(f.cveID ?? f.vulnID) in \(f.package) \(f.installed) (\(f.source))."
        text += f.fixed.map { " Fix: \($0)." } ?? " No fix published yet."
        if alert.autoFixStarted { text += " Agent started on it." }
        if alert.alsoCount > 0 {
            text += " And \(alert.alsoCount) more already-known vulnerabilit\(alert.alsoCount == 1 ? "y" : "ies") found by the scan."
        }
        return text
    }

    @MainActor
    private static func post(_ alert: SecurityAlert, title: String, body: String) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if alert.cve?.isKEV == true { content.interruptionLevel = .timeSensitive }
        content.threadIdentifier = "security"
        var info: [String: String] = [findingKey: alert.finding.id]
        if let id = alert.project?.id { info[projectKey] = id.uuidString }
        content.userInfo = info
        let id = "security-\(alert.finding.id)-\(alert.level)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
