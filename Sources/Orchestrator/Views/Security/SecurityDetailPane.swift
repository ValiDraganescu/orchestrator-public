import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// The selected vulnerability: pills, description, In your projects (one
/// card per checkout), the field report, Where it came from, references.
struct SecurityDetailPane: View {
    let detail: SecurityDetailModel
    let actions: SecurityActions
    var budget: FieldReports.Budget? = nil

    private var cve: CVESummary { detail.cve }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXL) {
                header
                if !detail.hits.isEmpty {
                    section("In your projects") {
                        ForEach(detail.hits) { hit in
                            SecurityCheckoutHitCard(hit: hit, actions: actions)
                        }
                    }
                }
                section("Field report · X + web via Grok") {
                    FieldReportCard(cveID: cve.id, state: detail.fieldReport, compact: true, actions: actions, budget: budget)
                }
                if !detail.affectedLines.isEmpty {
                    section("Affected") {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(detail.affectedLines, id: \.self) { line in
                                Text(line).scaledFont(.system(size: 11, design: .monospaced)).foregroundStyle(AppShellTokens.secondaryInk)
                            }
                        }
                    }
                }
                if !detail.timeline.isEmpty {
                    section("Where it came from") {
                        SecurityTimeline(events: detail.timeline)
                    }
                }
                if !detail.references.isEmpty {
                    section("References") {
                        FlowLinks(urls: detail.references)
                    }
                }
            }
            .padding(AppShellTokens.paddingXL)
        }
        .textSelection(.enabled)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            HStack(spacing: AppShellTokens.paddingS) {
                SeverityPill(severity: cve.severity, score: cve.cvssScore)
                if cve.isKEV { KEVPill(dueAt: cve.kevDueAt) }
                if let epss = cve.epss { EPSSPill(epss: epss, percentile: cve.epssPercentile) }
                SSVCPill(exploitation: cve.ssvcExploitation, automatable: cve.ssvcAutomatable)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppShellTokens.paddingS) {
                    MonoText(cve.id, size: 12, color: .secondary)
                    if cve.state == "REJECTED" { Chip(label: "rejected", color: .secondary, style: .outlined, size: .compact) }
                }
                Text(cve.title.isEmpty ? cve.summary : cve.title)
                    .scaledFont(.title3.bold())
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !cve.title.isEmpty, !cve.summary.isEmpty {
                Text(cve.summary)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let solutions = cve.solutions, !solutions.isEmpty {
                Text("CNA solution: \(solutions)")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            SectionLabel(title)
            content()
        }
    }
}

/// One checkout under "In your projects": where, how, and what to do.
struct SecurityCheckoutHitCard: View {
    let hit: SecurityCheckoutHit
    let actions: SecurityActions

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingS) {
                Text(hit.projectName).scaledFont(.system(size: 12, weight: .semibold))
                Text(hit.checkoutLabel).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                if hit.possible { PossibleMatchPill() }
                Spacer()
            }
            Text(hit.whereLine).scaledFont(.system(size: 11, design: .monospaced)).foregroundStyle(AppShellTokens.secondaryInk)
            if let dep = hit.depLine {
                Text(dep).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.tertiaryInk)
            }
            HStack(spacing: AppShellTokens.paddingS) {
                SecurityFindingActions(findingID: hit.id, status: hit.status, agentSessionID: hit.agentSessionID,
                                       noFix: hit.noFix, isThisMac: hit.isThisMac, updateCommand: hit.updateCommand,
                                       finding: hit.finding, actions: actions,
                                       ignore: { actions.ignore(SecurityIgnoreTarget(findingID: hit.id, title: hit.whereLine, projectName: hit.projectName)) })
                if !hit.isThisMac, hit.status != .ignored {
                    Button("Open in project") { actions.openInProject(hit.id, hit.projectID) }.controlSize(.small)
                }
            }
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
    }
}

/// The action buttons of one finding, by state: Fix with agent | Agent
/// fixing… · Open agent | PR open (the fix's pull request, waiting for
/// main) | Mitigate with agent | Ignore… | Un-ignore | the update command
/// (This Mac); plus Copy for agent on a project finding.
struct SecurityFindingActions: View {
    let findingID: String
    let status: FindingStatus
    let agentSessionID: UUID?
    let noFix: Bool
    let isThisMac: Bool
    var updateCommand: String? = nil
    /// The finding, for Copy for agent (and its pull request link).
    var finding: Finding? = nil
    let actions: SecurityActions
    let ignore: () -> Void

    var body: some View {
        stateButtons
        if !isThisMac, let finding, status != .fixed, status != .ignored {
            Button { actions.copyForAgent(finding, false) } label: {
                Image(systemName: "doc.on.doc")
            }
            .controlSize(.small)
            .help("Copy for agent: a brief to fork a worktree from main, fix this, and open a pull request")
        }
    }

    @ViewBuilder
    private var stateButtons: some View {
        switch status {
        case .fixing:
            if let raw = finding?.prURL, let url = SecurityLinks.safe(raw) {
                Button { actions.openURL(url) } label: {
                    Label(Self.prLabel(url), systemImage: "arrow.triangle.pull")
                }
                .controlSize(.small)
                .help("The fix's pull request into main. The finding closes when main no longer has the version.")
            } else {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini).frame(width: 10, height: 10)
                    Text("Agent fixing…")
                        .scaledFont(.system(size: 11, weight: .medium))
                        .foregroundStyle(SecurityColors.fixing)
                }
            }
            if let agentSessionID {
                Button("Open agent") { actions.openAgent(agentSessionID) }.controlSize(.small)
            }
        case .ignored:
            Button("Un-ignore") { actions.unignore(findingID) }.controlSize(.small)
        case .fixed:
            Chip(label: "fixed", color: .green, size: .compact)
        case .mitigated:
            Chip(label: "mitigated", color: SecurityColors.mitigated, size: .compact)
                .help("Named in main's .orchestrator/security-mitigations.json; reopens when the entry goes or the version moves")
            if !isThisMac, !noFix {
                Button("Fix with agent") { actions.fixWithAgent(findingID) }.controlSize(.small)
            }
        case .open:
            if isThisMac {
                if let updateCommand {
                    MonoText(updateCommand, size: 11, color: .secondary)
                        .textSelection(.enabled)
                        .help("Fix with agent is not offered for This Mac; run the update yourself")
                }
            } else if noFix {
                Button("Mitigate with agent") { actions.mitigateWithAgent(findingID) }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Fix with agent") { actions.fixWithAgent(findingID) }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            }
            Button("Ignore…", action: ignore).controlSize(.small)
        }
    }

    /// "PR #123" from a GitHub pull request URL, else "PR open".
    static func prLabel(_ url: URL) -> String {
        let parts = url.pathComponents
        if let i = parts.firstIndex(of: "pull"), i + 1 < parts.count, Int(parts[i + 1]) != nil { return "PR #\(parts[i + 1])" }
        return "PR open"
    }
}

/// "08:12  Published by CNA GitHub (GHSA)" lines; a missing time is "—".
struct SecurityTimeline: View {
    let events: [SecurityTimelineEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(events) { event in
                HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                    Text(event.at.map(SecurityFormatting.clock) ?? "—")
                        .scaledFont(.system(size: 11, design: .monospaced))
                        .foregroundStyle(event.at == nil ? Color.secondary.opacity(0.6) : Color.secondary)
                        .frame(width: 44, alignment: .trailing)
                    Text(event.text)
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(event.at == nil ? Color.secondary : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Reference links wrapped over lines, labelled by host.
struct FlowLinks: View {
    let urls: [URL]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(urls, id: \.absoluteString) { url in
                Link(destination: url) {
                    Label(SecurityLinks.label(url), systemImage: "arrow.up.right.square")
                        .scaledFont(.system(size: 11))
                        .lineLimit(1)
                }
                .help(url.absoluteString)
            }
        }
    }
}

#Preview("Detail pane") {
    SecurityDetailPane(detail: SecurityMockData.undiciDetail, actions: .noop, budget: FieldReports.Budget(spentTodayUSD: 0.69))
        .frame(width: 420, height: 800)
        .background(AppShellTokens.contentBackground, in: Rectangle())
}
