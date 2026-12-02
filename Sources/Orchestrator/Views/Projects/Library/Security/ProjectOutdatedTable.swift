import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// The Outdated view: the main branch's direct dependencies (and SwiftPM
/// pins) behind their newest stable release, major first. Filter by name
/// and step; Copy for agent / Upgrade with agent for one row or every row
/// shown; Check now asks the registries again. A flat `LazyVStack`.
struct ProjectOutdatedTable: View {
    let report: OutdatedReport
    let projectID: UUID
    let mainCheckout: String
    /// Only starred projects are checked on a schedule.
    let starred: Bool
    let actions: SecurityActions
    @State private var filter = ""
    /// nil = every step.
    @State private var kind: UpdateKind?
    /// The card's measured width: Released and Lockfile give way first.
    @State private var width: CGFloat = 0

    /// Package (min) · Installed → latest · Step · Released · Lockfile · actions.
    static let columnWidths: [CGFloat] = [160, 170, 56, 70, 160, 52]
    private var columns: Columns {
        let gaps = AppShellTokens.paddingL
        let widths = Self.columnWidths.map { $0 + gaps }
        let shown = Set(PaneFit.shown(widths, dropOrder: [4, 3], into: width - 2 * AppShellTokens.paddingL))
        return Columns(released: shown.contains(3), lockfile: shown.contains(4))
    }

    struct Columns: Equatable {
        var released = true
        var lockfile = true
    }

    private var filtered: [OutdatedPackage] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return report.packages.filter { p in
            (kind == nil || p.kind == kind) && (q.isEmpty || p.name.lowercased().contains(q) || p.sources.joined().lowercased().contains(q))
        }
    }

    var body: some View {
        let rows = filtered
        VStack(spacing: 0) {
            toolbar(rows)
            header
            if report.packages.isEmpty {
                empty
                    .padding(.vertical, AppShellTokens.paddingXL)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        ProjectOutdatedRowView(row: row, columns: columns,
                                               copy: { actions.copyUpgrade(projectID, [row]) },
                                               upgrade: { actions.upgradeWithAgent(projectID, [row]) })
                    }
                }
            }
            footer
        }
        // The width the card is offered, not its content's: the columns shown change the
        // content's width, so measuring that flipped Released / Lockfile on and off forever.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
    }

    /// One line when it fits, else the filters over the buttons.
    private func toolbar(_ rows: [OutdatedPackage]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppShellTokens.paddingM) {
                filters
                Spacer(minLength: 0)
                buttons(rows)
            }
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                HStack(spacing: AppShellTokens.paddingM) { filters }
                HStack(spacing: AppShellTokens.paddingM) {
                    Spacer(minLength: 0)
                    buttons(rows)
                }
            }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
    }

    @ViewBuilder
    private var filters: some View {
        SearchBar(placeholder: "Filter packages\u{2026}", text: $filter)
            .frame(minWidth: 140, maxWidth: 240)
        Picker("Step", selection: $kind) {
            Text("All \(report.packages.count)").tag(UpdateKind?.none)
            ForEach(UpdateKind.allCases, id: \.self) { k in
                Text("\(k.label.capitalized) \(report.count(k))").tag(UpdateKind?.some(k))
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder
    private func buttons(_ rows: [OutdatedPackage]) -> some View {
            Button {
                actions.copyUpgrade(projectID, rows)
            } label: {
                Label("Copy for agent", systemImage: "doc.on.doc")
            }
            .controlSize(.small)
            .disabled(rows.isEmpty)
            .help("Copy a brief that upgrades the \(rows.count) package\(rows.count == 1 ? "" : "s") shown, in a fresh worktree from main, with a pull request back")
            Button {
                actions.upgradeWithAgent(projectID, rows)
            } label: {
                Label("Upgrade with agent", systemImage: "arrow.up.circle")
            }
            .controlSize(.small)
            .disabled(rows.isEmpty)
            .help("Start an agent in a fresh worktree from main that upgrades the \(rows.count) package\(rows.count == 1 ? "" : "s") shown and opens a pull request")
    }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            SectionLabel("Package").frame(maxWidth: .infinity, alignment: .leading)
            SectionLabel("Installed → latest").frame(width: 170, alignment: .leading)
            SectionLabel("Step").frame(width: 56, alignment: .leading)
            if columns.released { SectionLabel("Released").frame(width: 70, alignment: .leading) }
            if columns.lockfile { SectionLabel("Lockfile").frame(width: 160, alignment: .leading) }
            Color.clear.frame(width: 52)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private var empty: some View {
        if report.tracked == 0 {
            EmptyState(icon: "shippingbox", iconSize: 36, iconColor: Color.secondary.opacity(0.5), title: "Nothing tracked",
                       message: "The outdated check follows the direct dependencies in npm, PyPI, crates.io, Go, RubyGems and Packagist lockfiles, and every SwiftPM pin. The main branch has none of those.") {}
        } else if report.checkedAt == nil {
            EmptyState(icon: "arrow.up.circle", iconSize: 36, iconColor: Color.secondary.opacity(0.5), title: "Not checked yet",
                       message: "\(report.tracked) package\(report.tracked == 1 ? "" : "s") to look up in their registries.") {
                Button("Check now") { actions.checkReleases(projectID, mainCheckout) }.controlSize(.small)
            }
        } else {
            EmptyState(icon: "checkmark.circle", iconSize: 36, iconColor: Color.green.opacity(0.7), title: "Up to date",
                       message: "Every tracked dependency of the main branch is on its newest stable release.") {}
        }
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
            VStack(alignment: .leading, spacing: 2) {
                Text(footerLine).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                ForEach(report.errors, id: \.self) { e in
                    Label(e, systemImage: "exclamationmark.triangle").scaledFont(.system(size: 10)).foregroundStyle(.orange).lineLimit(1)
                }
            }
            Spacer()
            Button("Check now") { actions.checkReleases(projectID, mainCheckout) }
                .controlSize(.small)
                .disabled(report.tracked == 0)
                .help("Ask every registry again for this project's tracked packages")
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }

    private var footerLine: String {
        var parts = ["\(report.tracked) tracked on main"]
        if let at = report.checkedAt { parts.append("registries read \(SecurityFormatting.ago(at))") }
        if report.unknown > 0 { parts.append("\(report.unknown) unreadable") }
        parts.append(starred ? "re-checked on the Package registries schedule" : "not starred: checked on Rescan or Check now only")
        return parts.joined(separator: " · ")
    }
}

private struct ProjectOutdatedRowView: View {
    let row: OutdatedPackage
    let columns: ProjectOutdatedTable.Columns
    let copy: () -> Void
    let upgrade: () -> Void

    var body: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: AppShellTokens.paddingS) {
                    Text(row.name).scaledFont(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(row.ecosystem.rawValue).scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk)
                    if row.openFindings > 0 {
                        Chip(label: "\(row.openFindings) vuln\(row.openFindings == 1 ? "" : "s")", color: SecurityColors.noFix, size: .compact)
                    }
                }
                if let moved = row.movedTo {
                    Text("new major is \(moved)").scaledFont(.system(size: 10)).foregroundStyle(AppShellTokens.tertiaryInk).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                MonoText(row.installed, size: 11, color: .secondary)
                Text("→").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.tertiaryInk)
                MonoText(row.latest, size: 11, color: .primary)
            }
            .lineLimit(1)
            .frame(width: 170, alignment: .leading)
            Chip(label: row.kind.label, color: Self.color(row.kind), size: .compact)
                .frame(width: 56, alignment: .leading)
            if columns.released {
                Text(row.publishedAt.map { SecurityFormatting.age($0) } ?? "—")
                    .scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(width: 70, alignment: .leading)
            }
            if columns.lockfile {
                MonoText(row.sources.joined(separator: ", "), size: 11, color: .secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(width: 160, alignment: .leading)
            }
            HStack(spacing: 6) {
                Button(action: copy) { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy an upgrade brief for \(row.name) → \(row.latest)")
                Button(action: upgrade) { Image(systemName: "arrow.up.circle") }
                    .buttonStyle(.borderless)
                    .help("Upgrade \(row.name) to \(row.latest) with an agent (fresh worktree from main, pull request)")
            }
            .frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) { Divider().opacity(0.25) }
    }

    /// Text says the step too, so colour is never the only signal.
    static func color(_ kind: UpdateKind) -> Color {
        switch kind {
        case .major: return .orange
        case .minor: return .accentColor
        case .patch: return .secondary
        }
    }
}

#Preview("Outdated") {
    ProjectOutdatedTable(report: OutdatedReport(packages: [
        OutdatedPackage(ecosystem: .npm, name: "next", installed: "14.2.3", latest: "15.5.0", kind: .major,
                        publishedAt: Date().addingTimeInterval(-3 * 86_400), sources: ["pnpm-lock.yaml"], direct: true, openFindings: 2),
        OutdatedPackage(ecosystem: .go, name: "github.com/spf13/cobra", installed: "v1.8.0", latest: "v1.9.1", kind: .minor,
                        sources: ["go.mod"], direct: true),
        OutdatedPackage(ecosystem: .swiftURL, name: "https://github.com/migueldeicaza/SwiftTerm", installed: "1.2.4", latest: "1.2.5", kind: .patch,
                        sources: ["Package.resolved"], direct: false),
    ], tracked: 24, checkedAt: Date().addingTimeInterval(-3600)), projectID: UUID(), mainCheckout: "/tmp/x", starred: true, actions: SecurityActions())
    .padding()
    .frame(width: 900)
    .background(AppShellTokens.contentBackground, in: Rectangle())
}
