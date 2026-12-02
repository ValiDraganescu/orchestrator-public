import SwiftUI
import OrchestratorDatabases
import OrchestratorUI

/// Screen 5: a write waiting for the operator, an agent's `db_execute` or
/// the operator's own write on an ask-each-time connection. Who wants it,
/// why, the SQL, the dry run (tags, affected rows, error, a sample), a note
/// back to the agent, Deny / Run it. No "always allow". Hoisted on the
/// Databases page, driven by the project's running (or just finished) write
/// first, then its first pending approval. Run it works whatever the dry
/// run said ("Run Anyway" when it failed). Once approved the sheet stays:
/// the statement running, N of M, the time, Cancel; then the outcome and
/// Done.
struct ApprovalSheet: View {
    let approval: WriteApproval
    let onOpenInConsole: (String, UUID) -> Void
    @EnvironmentObject private var store: DatabaseExplorerStore
    @State private var note = ""

    private var connection: DatabaseConnection? { store.connection(approval.connectionID) }
    private var run: ApprovalRun? { store.approvalRun(approval.id) }
    private var dryRunFailed: Bool { approval.dryRun?.error != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
                    if connection?.environment == .prod {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.octagon.fill")
                            Text("This writes to PROD. Read the dry run before you run it.")
                                .scaledFont(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(AppShellTokens.paddingM)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(DatabasesStyle.prod.opacity(0.85)))
                    }
                    ReadOnlyCodeView(text: approval.sql)
                        .frame(height: min(220, max(70, CGFloat(approval.sql.split(separator: "\n").count) * 19 + 24)))
                        .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1))
                    dryRun
                    if let run {
                        RunProgress(run: run)
                    } else {
                        noteField
                    }
                }
                .padding(AppShellTokens.paddingXL)
            }
            Divider()
            footer
                .padding(.horizontal, AppShellTokens.paddingXL)
                .padding(.vertical, AppShellTokens.paddingL)
        }
        .frame(width: 720)
        .frame(minHeight: 420, maxHeight: 760)
        .background(AppShellTokens.panelBackground, in: Rectangle())
        .interactiveDismissDisabled()
    }

    private var noteField: some View {
        VStack(alignment: .leading, spacing: 5) {
                        Text(approval.origin == nil ? "Note (kept with the decision)" : "Note to the agent (sent with your answer)")
                            .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                        TextField("Optional, e.g. only Acme's invoices", text: $note)
                            .textFieldStyle(.plain)
                            .databaseField()
        }
    }

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Button("Open in Console") { onOpenInConsole(approval.sql, approval.connectionID) }
            if let run {
                Spacer()
                switch run.phase {
                case .running:
                    Button("Cancel", role: .destructive) { store.cancelApprovalRun(approval.id) }
                        .help("Stops the statement on the server; the transaction rolls back")
                case .cancelling:
                    Button("Cancelling…") {}.disabled(true)
                case .finished:
                    Button("Done") { store.dismissApprovalRun(approval.id) }
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Waiting since \(DatabasesStyle.relative(approval.createdAt))").scaledFont(.caption).foregroundStyle(AppShellTokens.tertiaryInk)
                Spacer()
                Button("Deny", role: .destructive) { store.decide(approval.id, approve: false, note: note) }
                    .keyboardShortcut(.cancelAction)
                if dryRunFailed {
                    // No Return shortcut: running past a failed dry run is a click.
                    Button("Run Anyway") { store.decide(approval.id, approve: true, note: note) }
                        .help("The dry run didn't pass; this runs it for real, in one transaction")
                } else {
                    Button("Run It") { store.decide(approval.id, approve: true, note: note) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private var title: String {
        let target = connection.map { "\($0.name) · \($0.database)" } ?? "a connection"
        if let origin = approval.origin {
            let from = origin.projectName.map { "\(origin.name) (\($0))" } ?? origin.name
            return "\(from) wants to write to \(target)"
        }
        return "Your write to \(target)"
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "cylinder.split.1x2.fill")
                .foregroundStyle(DatabasesStyle.staging)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(DatabasesStyle.staging.opacity(0.18)))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let env = connection?.environment { EnvDot(environment: env) }
                    Text(title).scaledFont(.system(size: 15, weight: .semibold))
                }
                if let reason = approval.reason, !reason.isEmpty {
                    Text("\u{201C}\(reason)\u{201D}").scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            Spacer()
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingL)
    }

    @ViewBuilder
    private var dryRun: some View {
        if let dry = approval.dryRun {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Dry run").scaledFont(.system(size: 12.5, weight: .semibold))
                    Text(summary(dry)).scaledFont(.callout).foregroundStyle(dry.error == nil ? Color.primary : DatabasesStyle.prod)
                        .textSelection(.enabled)
                }
                .padding(AppShellTokens.paddingM)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard)
                    .fill((dry.error == nil ? DatabasesStyle.staging : DatabasesStyle.prod).opacity(0.12)))
                ForEach(Array(dry.notices.enumerated()), id: \.offset) { _, n in
                    Text("\(n.severity): \(n.message)").scaledFont(.caption).foregroundStyle(DatabasesStyle.staging)
                }
                if let sample = dry.sample, !sample.rows.isEmpty {
                    Text("Sample of changed rows").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                    ResultGrid(result: sample, identity: "approval:\(approval.id)")
                        .frame(height: min(200, CGFloat(sample.rows.count) * 20 + 40))
                        .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium))
                }
            }
        } else {
            Text("No dry run.").scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk)
        }
    }

    private func summary(_ dry: DryRunSummary) -> String {
        if let error = dry.error { return "would fail: \(error)" }
        let parts = dry.statements.map { s -> String in
            if let n = s.affectedRows, !s.commandTag.isEmpty {
                let verb = s.commandTag.split(separator: " ").first.map { String($0).lowercased() } ?? s.commandTag
                return "\(verb) \(n.formatted()) rows"
            }
            return s.commandTag
        }
        return (parts.isEmpty ? ["nothing"] : parts).joined(separator: " · ") + " · rolled back · \(DatabasesStyle.duration(dry.duration))"
    }
}

/// An approved write while it runs: the statement running now, how many
/// are done, the time so far (ticking once a second, only while running);
/// then the outcome.
private struct RunProgress: View {
    let run: ApprovalRun

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            switch run.phase {
            case .running, .cancelling:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(run.phase == .cancelling ? "Cancelling…" : "Running")
                        .scaledFont(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    TimelineView(.periodic(from: run.startedAt, by: 1)) { context in
                        Text(DatabaseExplorerStore.elapsed(since: run.startedAt, to: context.date))
                            .scaledFont(.callout.monospacedDigit())
                            .foregroundStyle(AppShellTokens.secondaryInk)
                    }
                }
                ProgressView(value: Double(run.completed), total: Double(max(run.statementCount, 1)))
                Text(stepLine)
                    .scaledFont(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
            case .finished(let succeeded, let outcome):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(succeeded ? Color.green : DatabasesStyle.prod)
                    Text(succeeded ? "Committed" : "Failed")
                        .scaledFont(.system(size: 12.5, weight: .semibold))
                    Text(outcome)
                        .scaledFont(.callout)
                        .foregroundStyle(succeeded ? Color.primary : DatabasesStyle.prod)
                        .textSelection(.enabled)
                    Spacer()
                    if let end = run.finishedAt {
                        Text(DatabaseExplorerStore.elapsed(since: run.startedAt, to: end))
                            .scaledFont(.callout.monospacedDigit())
                            .foregroundStyle(AppShellTokens.secondaryInk)
                    }
                }
            }
        }
        .padding(AppShellTokens.paddingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(Color.accentColor.opacity(0.08)))
    }

    private var stepLine: String {
        let count = run.statementCount
        guard let current = run.current else { return "Connecting…" }
        if run.completed >= count { return "\(current) · \(count) of \(count) statements done" }
        return "Statement \(run.completed + 1) of \(count): \(current)"
    }
}
