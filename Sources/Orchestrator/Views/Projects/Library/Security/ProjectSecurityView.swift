import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// Project ▸ Library ▸ Security: the project's one report, its main
/// branch's (spec §9), and every checkout's delta against it. Header (the
/// ref and commit, when fetched and scanned), the scoped checkout's delta
/// ("This worktree"), tiles, Findings | Dependencies, the table, the other
/// branches, lockfiles scanned. Loads from `SecurityStore` keyed on
/// `changeCount` and the deltas; its in-memory state (mode, selected
/// finding, expanded report) lives in `ProjectWorkspaceUI`, so switching
/// projects and back keeps it.
struct ProjectSecurityView: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var terminals: TerminalStore
    @EnvironmentObject private var store: SecurityStore

    var body: some View {
        ProjectSecurityBody(root: root, workspace: state.workspace(for: root), store: store, ui: state.security, scope: state.worktreeScope,
                            actions: SecurityActions.make(store: store, terminals: terminals, state: state),
                            requested: state.security.reportsRequested)
    }
}

private struct ProjectSecurityBody: View {
    @ObservedObject var root: RootProject
    @EnvironmentObject private var terminals: TerminalStore
    @ObservedObject var workspace: ProjectWorkspaceUI
    @ObservedObject var store: SecurityStore
    @ObservedObject var ui: SecurityTabUIState
    let scope: WorktreeScope
    let actions: SecurityActions
    let requested: Set<String>
    @State private var model: ProjectSecurityModel?
    @State private var loaded = false

    private struct LoadKey: Equatable {
        var change: Int
        var requested: Set<String>
        /// Each checkout's last delta computation.
        var deltas: [String: Date]
        var head: MainBranchHead?
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXL) {
                header
                if let model, loaded {
                    if let current = currentBranch(model) {
                        BranchDeltaCard(row: current, projectID: root.id, isCurrent: true, actions: actions)
                    }
                    ProjectSecurityTiles(model: model)
                    switch workspace.securityMode {
                    case .findings:
                        ProjectSecurityFindingsTable(model: model, workspace: workspace, actions: actions, projectName: root.displayTitle)
                    case .outdated:
                        ProjectOutdatedTable(report: model.outdated, projectID: root.id, mainCheckout: root.cwd,
                                             starred: terminals.isStarred(root.id), actions: actions)
                    case .dependencies:
                        ProjectDependenciesTable(rows: model.dependencies)
                    }
                    ProjectSecurityBranches(rows: model.branches.filter { $0.checkoutPath != currentPath }, projectID: root.id, actions: actions)
                    ProjectSecurityFooter(model: model)
                } else if model == nil && loaded {
                    if let phase {
                        EmptyState(icon: "shield", iconSize: 40, iconColor: Color.secondary.opacity(0.5), title: "Scanning",
                                   message: "CVE Watch is \(phase.label.dropLast()) on the main branch. Findings land here as soon as matching ends.") {
                            ProgressView().controlSize(.small)
                        }
                    } else {
                        EmptyState(icon: "shield", iconSize: 40, iconColor: Color.secondary.opacity(0.5), title: "Not scanned yet",
                                   message: terminals.isStarred(root.id)
                                       ? "CVE Watch reads the main branch's lockfiles, Dockerfiles and compose files from git once it is fetched, and checks every worktree's changes against it."
                                       : "Only starred projects are scanned on their own. Press Rescan to read this one's main branch now; it stays silent (no notifications, no automatic fix agents) until you star it.") {
                            Button("Rescan") { actions.rescan(root.id) }.controlSize(.small).disabled(projectScanning)
                        }
                    }
                } else {
                    HStack(spacing: AppShellTokens.paddingS) {
                        ProgressView().controlSize(.small)
                        Text("Reading the scan…").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                    }
                }
            }
            .padding(AppShellTokens.paddingXL)
        }
        // No ground of its own: the cards sit on the window's.
        .overlay(alignment: .bottom) {
            if let toast = ui.toast {
                ActionToast(text: toast, icon: "checkmark.shield.fill")
                    .padding(.bottom, AppShellTokens.paddingXL)
                    .transition(.opacity)
            }
        }
        .onChange(of: ui.toast) { _, value in
            guard value != nil else { return }
            ActionToast.scheduleDismiss(after: 5, current: $ui.toast)
        }
        .task(id: LoadKey(change: store.changeCount, requested: requested,
                          deltas: Dictionary(store.deltas(projectID: root.id, mainCheckout: root.cwd).map { ($0.checkoutPath, $0.checkedAt) }, uniquingKeysWith: { a, _ in a }),
                          head: store.mainHeads[root.id])) {
            let loaded = await ProjectSecurityLoader.load(store: store, root: root, requested: requested)
            guard !Task.isCancelled else { return }
            model = loaded.scannedAt == nil && loaded.dependencyCount == 0 && loaded.findings.isEmpty && loaded.branches.isEmpty ? nil : loaded
            self.loaded = true
        }
    }

    /// The checkout the page is scoped to (the worktree picker's choice).
    private var currentPath: String {
        switch scope {
        case .main: return root.cwd
        case .worktree(let path): return path
        }
    }

    /// Its delta, shown above the report: always for a worktree, for the
    /// main checkout only when it is on a branch that changes something.
    private func currentBranch(_ model: ProjectSecurityModel) -> BranchDeltaRow? {
        guard let row = model.branches.first(where: { $0.checkoutPath == currentPath }) else { return nil }
        if row.isMainCheckout && row.quiet && row.delta.changes.isEmpty { return nil }
        return row
    }

    /// Title, mode and Rescan on one line; under the title when the pane
    /// is narrow (the 900pt window).
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingL) {
                titleBlock
                Spacer()
                headerControls
            }
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                titleBlock
                HStack(spacing: AppShellTokens.paddingL) {
                    headerControls
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Security").scaledFont(.title2.bold())
            HStack(spacing: AppShellTokens.paddingS) {
                if projectScanning { ProgressView().controlSize(.mini) }
                Text(scanLine).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            }
            if let error = store.mainHeads[root.id]?.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .scaledFont(.caption).foregroundStyle(.orange).lineLimit(2)
            }
        }
    }

    @ViewBuilder
    private var headerControls: some View {
        Picker("Mode", selection: $workspace.securityMode) {
            Text("Findings").tag(ProjectSecurityMode.findings)
            Text("Outdated").tag(ProjectSecurityMode.outdated)
            Text("Dependencies").tag(ProjectSecurityMode.dependencies)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        Button {
            actions.rescan(root.id)
        } label: {
            if store.rescanning.contains(root.id) {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Rescanning…")
                }
            } else {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
        }
        .controlSize(.small)
        .disabled(projectScanning)
        .help(projectScanning ? "A scan is running" : "Fetch the main branch, read its lockfiles again, re-match, and re-check every worktree")
    }

    private var mainScope: InventoryScope { .checkout(projectID: root.id, checkoutPath: root.cwd) }

    /// The report's scan phase, if one is running.
    private var phase: ScanPhase? { store.scanning[mainScope] }

    private var projectScanning: Bool { store.isScanning(projectID: root.id) }

    private var scanLine: String {
        let head = store.mainHeads[root.id]
        let label = ProjectSecurityLoader.reportLabel(head)
        if store.rescanning.contains(root.id), phase == nil { return "\(label) · fetching…" }
        if let phase { return "\(label) · \(phase.label)" }
        guard let at = model?.scannedAt else { return "\(label) · not scanned yet" }
        var parts = [label]
        if let fetched = head?.fetchedAt { parts.append("fetched \(SecurityFormatting.ago(fetched))") }
        parts.append("scanned \(SecurityFormatting.ago(at))")
        return parts.joined(separator: " · ")
    }
}

/// Open findings · Outdated · Dependencies · Oldest open · Ignored.
struct ProjectSecurityTiles: View {
    let model: ProjectSecurityModel

    var body: some View {
        // Wraps to two rows in a narrow pane instead of squeezing the labels.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: AppShellTokens.paddingL)], spacing: AppShellTokens.paddingL) {
            tile("Open findings", "\(model.openCount)", openDetail, "exclamationmark.shield",
                 model.kevCount > 0 ? SecurityColors.kev : SecurityColors.severity(model.criticalCount > 0 ? Severity.critical : (model.openCount > 0 ? Severity.high : Severity.none)))
            tile("Outdated", "\(model.outdated.packages.count)", outdatedDetail, "arrow.up.circle",
                 model.outdated.count(.major) > 0 ? Color.orange : (model.outdated.packages.isEmpty ? Color.secondary : Color.accentColor))
            tile("Dependencies", SecurityFormatting.count(model.dependencyCount),
                 "\(model.lockfiles.count) lockfile\(model.lockfiles.count == 1 ? "" : "s") · \(model.directCount) direct", "shippingbox", .secondary)
            tile("Oldest open", model.oldestOpenAt.map { SecurityFormatting.age($0) } ?? "—",
                 model.oldestOpenPackage ?? "nothing open", "clock", .secondary)
            tile("Ignored", "\(model.ignoredCount)",
                 model.nextReviewAt.map { "with reasons · review \(SecurityFormatting.shortDate($0))" } ?? (model.ignoredCount > 0 ? "with reasons" : "none"),
                 "eye.slash", .secondary)
        }
    }

    private var outdatedDetail: String {
        let o = model.outdated
        if o.tracked == 0 { return "nothing tracked" }
        if o.checkedAt == nil { return "registries not checked yet" }
        if o.packages.isEmpty { return "all \(o.tracked) up to date" }
        return UpdateKind.allCases.compactMap { k in o.count(k) > 0 ? "\(o.count(k)) \(k.label)" : nil }.joined(separator: " · ")
    }

    private var openDetail: String {
        var parts: [String] = []
        if model.criticalCount > 0 { parts.append("\(model.criticalCount) critical") }
        if model.kevCount > 0 { parts.append("\(model.kevCount) KEV") }
        if model.noFixCount > 0 { parts.append("\(model.noFixCount) no fix yet") }
        if model.mitigatedCount > 0 { parts.append("\(model.mitigatedCount) mitigated") }
        return parts.isEmpty ? (model.openCount == 0 ? "clean" : "none critical") : parts.joined(separator: " · ")
    }

    private func tile(_ label: String, _ value: String, _ detail: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .scaledFont(.system(size: 16))
                .foregroundStyle(color)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall + 2).fill(color.opacity(0.15)))
            VStack(alignment: .leading, spacing: 1) {
                Text(value).scaledFont(.title3.bold().monospacedDigit())
                Text(label).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                Text(detail).scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
    }
}

/// Lockfiles scanned (on the main branch) · parse problems.
struct ProjectSecurityFooter: View {
    let model: ProjectSecurityModel

    var body: some View {
        HStack(alignment: .top, spacing: AppShellTokens.paddingXL) {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                SectionLabel("Lockfiles scanned on \(model.checkoutLabel)")
                if model.lockfiles.isEmpty {
                    Text("No lockfile, Dockerfile or compose file found.").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                }
                ForEach(model.lockfiles) { file in
                    HStack(spacing: AppShellTokens.paddingM) {
                        MonoText(file.path, size: 11, color: .primary)
                        Chip(label: file.ecosystemLabel, color: .secondary, style: .outlined, size: .compact)
                        Spacer()
                        Text(SecurityFormatting.count(file.packageCount))
                            .scaledFont(.system(size: 11).monospacedDigit()).foregroundStyle(AppShellTokens.secondaryInk)
                    }
                }
                ForEach(model.parseProblems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .scaledFont(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(AppShellTokens.paddingL)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
    }
}

#Preview("Project security tiles + footer") {
    VStack(spacing: 16) {
        ProjectSecurityTiles(model: SecurityMockData.projectItem)
        ProjectSecurityFooter(model: SecurityMockData.projectItem)
    }
    .padding()
    .frame(width: 900)
    .background(AppShellTokens.contentBackground, in: Rectangle())
}
