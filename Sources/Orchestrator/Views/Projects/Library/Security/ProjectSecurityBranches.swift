import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// Every checkout's delta against the main branch (worktrees, and the main
/// checkout when it is on another branch): a card per checkout whose
/// dependency changes bring in or resolve something, one line for the
/// clean ones. The checkout the page is scoped to is shown on its own
/// above the report (`BranchDeltaCard` with `isCurrent`), not here.
struct ProjectSecurityBranches: View {
    let rows: [BranchDeltaRow]
    let projectID: UUID
    let actions: SecurityActions

    var body: some View {
        let loud = rows.filter { !$0.quiet }
        let clean = rows.filter(\.quiet).filter { !$0.isMainCheckout || !$0.delta.changes.isEmpty }
        if !loud.isEmpty || !clean.isEmpty {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                SectionLabel("Branches")
                ForEach(loud) { row in
                    BranchDeltaCard(row: row, projectID: projectID, isCurrent: false, actions: actions)
                }
                if !clean.isEmpty {
                    Label("Bring in nothing new: \(clean.map(\.label).joined(separator: ", "))", systemImage: "checkmark.shield")
                        .scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
        }
    }
}

/// One checkout's delta: its branch, what it brings in (each with Copy
/// for agent and Send to agent), what of main's it resolves.
struct BranchDeltaCard: View {
    let row: BranchDeltaRow
    let projectID: UUID
    /// The checkout the page is scoped to ("This worktree").
    let isCurrent: Bool
    let actions: SecurityActions

    var body: some View {
        let agents = SecurityBranchAgents.agents(projectID: projectID, checkout: row.checkoutPath)
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(AppShellTokens.secondaryInk)
                if isCurrent {
                    Text(row.isMainCheckout ? "This checkout" : "This worktree").scaledFont(.system(size: 12, weight: .semibold))
                }
                MonoText(row.label, size: 12, color: isCurrent ? .secondary : .primary)
                Text("vs \(row.delta.mainRef)").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.tertiaryInk)
                if !row.introduced.isEmpty {
                    Chip(label: "brings in \(row.introduced.count)", color: .red, size: .compact)
                }
                if !row.delta.resolves.isEmpty {
                    Chip(label: "resolves \(row.delta.resolves.count)", color: .green, size: .compact)
                }
                Spacer()
                Text("\(row.delta.changes.count) dependency change\(row.delta.changes.count == 1 ? "" : "s") · checked \(SecurityFormatting.ago(row.delta.checkedAt))")
                    .scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk)
            }
            if let error = row.delta.error {
                Label(error, systemImage: "exclamationmark.triangle").scaledFont(.system(size: 11)).foregroundStyle(.orange)
            } else if row.introduced.isEmpty {
                Text(row.delta.resolves.isEmpty
                     ? "Its dependency changes bring in no known vulnerability."
                     : "Its upgrades resolve \(row.delta.resolves.count) of main's findings and bring in nothing new.")
                    .scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
            }
            ForEach(row.introduced) { finding in
                BranchFindingLine(row: finding, agents: agents, actions: actions)
            }
            ForEach(row.delta.problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle").scaledFont(.system(size: 10)).foregroundStyle(.orange)
            }
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard)
            .stroke(row.introduced.isEmpty ? AppShellTokens.cardStroke : Color.red.opacity(0.45), lineWidth: AppShellTokens.cardStrokeWidth))
    }
}

/// One vulnerability a branch brings in: severity · package version · CVE ·
/// fixed version · Copy for agent · Send to agent.
struct BranchFindingLine: View {
    let row: ProjectFindingRow
    let agents: [TerminalSession]
    let actions: SecurityActions

    private var f: Finding { row.finding }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ProjectFindingColumns.gap) {
            HStack(spacing: 4) {
                SeverityPill(severity: row.severity, score: row.cve?.cvssScore)
                if row.isKEV { KEVPill(size: .compact) }
            }
            .frame(width: ProjectFindingColumns.severity, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(f.package).scaledFont(.system(size: 12, weight: .semibold))
                    MonoText(f.installed, size: 11, color: .secondary)
                }
                Text(row.cveLine).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk).lineLimit(2)
                MonoText(f.source, size: 10, color: .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let fixed = f.fixed {
                    HStack(spacing: 4) {
                        Text("fixed in").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.tertiaryInk)
                        MonoText(fixed, size: 11, color: .primary)
                    }
                } else {
                    Text("No fix published").scaledFont(.system(size: 11, weight: .medium)).foregroundStyle(SecurityColors.noFix)
                }
            }
            .frame(width: ProjectFindingColumns.versions, alignment: .leading)
            HStack(spacing: AppShellTokens.paddingS) {
                Button { actions.copyForAgent(f, true) } label: {
                    Label("Copy for agent", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .help("Copy a brief that tells an agent to fix this on this branch")
                sendButton
            }
            .frame(width: ProjectFindingColumns.actions, alignment: .leading)
        }
        .padding(.vertical, AppShellTokens.paddingS)
        .overlay(alignment: .top) { Divider().opacity(0.35) }
    }

    @ViewBuilder
    private var sendButton: some View {
        if agents.count == 1, let agent = agents.first {
            Button("Send to \(agent.displayTitle)") { actions.sendToAgent(f, agent.id, true) }
                .controlSize(.small)
                .lineLimit(1)
                .help("Send the brief as a task to the agent working in this checkout")
        } else if agents.count > 1 {
            Menu("Send to…") {
                ForEach(agents, id: \.id) { agent in
                    Button(agent.displayTitle) { actions.sendToAgent(f, agent.id, true) }
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
    }
}
