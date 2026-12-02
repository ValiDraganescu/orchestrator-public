import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// Screen 6: the selected connection's captures and findings. Capture
/// strip, New capture ▾ (1 h / 24 h / 7 d), Check now (structural checks),
/// filter chips, the list, the picked finding's detail and its copy
/// formats. Findings only find; fixing is someone else's job.
struct FindingsView: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    @ObservedObject var model: DatabasesPageModel
    @EnvironmentObject private var store: DatabaseExplorerStore
    @State private var checking = false

    private var connections: [DatabaseConnection] { store.connections[root.id] ?? [] }
    private var connection: DatabaseConnection? {
        workspace.selectedConnectionID.flatMap { store.connection($0) } ?? connections.first
    }
    private var captures: [Capture] {
        guard let c = connection else { return [] }
        return (store.captures[root.id] ?? []).filter { $0.connectionID == c.id }
    }
    private var capture: Capture? {
        captures.first { $0.id == model.selectedCaptureID } ?? captures.first
    }
    private var allFindings: [DatabaseFinding] {
        guard let c = connection else { return [] }
        return (store.findings[root.id] ?? []).filter { $0.connectionID == c.id && $0.status != .setAside }
    }
    private var shown: [DatabaseFinding] {
        allFindings.filter { model.findingsFilter.includes($0.category) }
    }
    private var selected: DatabaseFinding? {
        shown.first { $0.id == workspace.selectedFindingID } ?? shown.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            header
            CaptureStrip(capture: capture, findings: allFindings, readiness: connection.flatMap { model.readiness[$0.id] } ?? [])
            if let message = model.findingsMessage {
                HStack {
                    Text(message).scaledFont(.caption).foregroundStyle(DatabasesStyle.staging)
                    Spacer()
                    IconButton(symbol: "xmark", help: "Dismiss") { model.findingsMessage = nil }
                }
            }
            filters
            HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
                list.frame(width: 360)
                if let f = selected {
                    FindingDetail(root: root, workspace: workspace, model: model, finding: f, connectionName: connection?.name ?? "")
                        .id(f.id)
                } else {
                    EmptyState(icon: "checkmark.seal", iconSize: 32, title: allFindings.isEmpty ? "No findings" : "Nothing in this filter",
                               message: allFindings.isEmpty ? "Run a capture, or Check now for the structural checks (duplicate and missing-FK indexes, stale statistics, bloat)." : nil)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(AppShellTokens.paddingL)
        .background(AppShellTokens.contentBackground, in: Rectangle())
        .task(id: connection?.id) {
            guard let id = connection?.id else { return }
            let checks = await store.readiness(connectionID: id)
            model.readiness[id] = checks
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Text("Findings").scaledFont(.title2.bold())
            Menu {
                ForEach(connections) { c in
                    Button("\(c.name) · \(c.database)") {
                        workspace.selectedConnectionID = c.id
                        model.selectedCaptureID = nil
                    }
                }
                if !captures.isEmpty {
                    Divider()
                    ForEach(captures) { c in
                        Button(label(c)) { model.selectedCaptureID = c.id }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if let c = connection { EnvDot(environment: c.environment) }
                    Text(connection.map { "\($0.name)\(capture.map { " · " + label($0) } ?? "")" } ?? "No connection")
                        .scaledFont(.system(size: 12.5))
                }
            }
            .fixedSize()
            Menu("New Capture") {
                Button("1 hour") { start(3600) }
                Button("24 hours") { start(86_400) }
                Button("7 days") { start(7 * 86_400) }
                Divider()
                Button("24 hours, every week") { start(86_400, weekly: true) }
            }
            .fixedSize()
            .disabled(connection == nil || connection.flatMap { c in captures.first { $0.connectionID == c.id && $0.status == .running } } != nil)
            Button {
                checkNow()
            } label: {
                HStack(spacing: 4) {
                    if checking { ProgressView().controlSize(.mini) }
                    Text("Check Now")
                }
            }
            .disabled(connection == nil || checking)
            .help("Structural checks, no capture needed: duplicate / missing-FK indexes, stale statistics, bloat")
            Spacer()
            Button("Copy All") {
                guard !shown.isEmpty else { return }
                DatabasesStyle.copy(DatabaseExplorerStore.formatAll(shown, as: model.copyFormat, connectionName: connection?.name ?? ""))
                model.toast = "Copied \(shown.count) findings as \(model.copyFormat.title)"
            }
            .disabled(shown.isEmpty)
        }
        .controlSize(.small)
    }

    private func label(_ c: Capture) -> String {
        let window = c.endsAt.timeIntervalSince(c.startedAt)
        let length = window >= 86_400 * 2 ? "\(Int((window / 86_400).rounded())) d" : "\(Int((window / 3600).rounded())) h"
        switch c.status {
        case .running: return c.isScheduled ? "scheduled \(c.startedAt.formatted(date: .abbreviated, time: .omitted))" : "capturing \(length)"
        default: return "\(length) · \(c.startedAt.formatted(date: .abbreviated, time: .omitted))"
        }
    }

    private var filters: some View {
        HStack(spacing: 4) {
            ForEach(FindingsFilter.allCases, id: \.self) { f in
                let n = allFindings.filter { f.includes($0.category) }.count
                Button {
                    model.findingsFilter = f
                } label: {
                    Text(f == .all ? "All \(n)" : n > 0 ? "\(f.title) \(n)" : f.title)
                        .scaledFont(.system(size: 11.5, weight: model.findingsFilter == f ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .segmentHighlight(isSelected: model.findingsFilter == f)
                        .background(Capsule().fill(Color.primary.opacity(0.04)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(shown) { f in
                    row(f)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(AppShellTokens.panelBackground))
    }

    private func row(_ f: DatabaseFinding) -> some View {
        let isSelected = f.id == selected?.id
        return HStack(alignment: .top, spacing: 8) {
            FindingSeverityPill(severity: f.severity)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(f.title).scaledFont(.system(size: 12.5, weight: .medium)).lineLimit(2)
                    if f.isNew { Chip(label: "new", color: DatabasesStyle.link, size: .compact) }
                    if f.status == .gone { Chip(label: "gone", color: .secondary, size: .compact) }
                }
                Text(f.summary).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk).lineLimit(1)
            }
            Spacer(minLength: 4)
            IconButton(symbol: "doc.on.doc", help: "Copy as \(model.copyFormat.title)") {
                DatabasesStyle.copy(DatabaseExplorerStore.format(f, as: model.copyFormat, connectionName: connection?.name ?? ""))
                model.toast = "Copied as \(model.copyFormat.title)"
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).fill(isSelected ? DatabasesStyle.selection : .clear))
        .contentShape(Rectangle())
        .onTapGesture { workspace.selectedFindingID = f.id }
        .padding(.horizontal, 4)
    }

    // MARK: Actions

    private func start(_ window: TimeInterval, weekly: Bool = false) {
        guard let id = connection?.id else { return }
        Task {
            do {
                let c = try await store.startCapture(connectionID: id, window: window, repeatWeekly: weekly)
                model.selectedCaptureID = c.id
                model.findingsMessage = nil
            } catch {
                model.findingsMessage = error.localizedDescription
            }
            model.readiness[id] = await store.readiness(connectionID: id)
        }
    }

    private func checkNow() {
        guard let id = connection?.id else { return }
        checking = true
        Task {
            do {
                _ = try await store.structuralFindings(connectionID: id)
                model.findingsMessage = nil
            } catch {
                model.findingsMessage = error.localizedDescription
            }
            checking = false
        }
    }
}

struct FindingSeverityPill: View {
    let severity: FindingSeverity

    var body: some View {
        Text(severity.title.uppercased())
            .scaledFont(.system(size: 9, weight: .bold))
            .foregroundStyle(DatabasesStyle.color(severity))
            .frame(width: 52)
            .padding(.vertical, 2)
            .background(Capsule().fill(DatabasesStyle.color(severity).opacity(0.16)))
    }
}
