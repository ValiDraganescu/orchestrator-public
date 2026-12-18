import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The strip under every docs page (Features, Knowledge, Project tree): the docs branch's last
/// commit, whether it reaches the remote, and the operator's Publish and Commit now.
/// Everything shown is read by `ProjectDocsStore` off main; nothing here runs git.
struct ProjectDocsSyncStrip: View {
    @ObservedObject var project: RootProject
    @ObservedObject var store: ProjectDocsStore

    var body: some View {
        let id = project.id
        DocsSyncStripView(
            state: store.syncState(of: id),
            lastCommit: store.syncs[id]?.lastCommit,
            folder: store.folder(of: id),
            folderPath: ProjectDocsText.folderPath(project, store: store),
            activity: store.syncActivity[id],
            publishError: store.publishErrors[id],
            onPublish: { Task { await store.publish(id) } },
            onCommit: { Task { await store.commitNow(id) } },
            onDismissPublishError: { store.dismissPublishError(id) })
    }
}

/// The strip itself, from plain values (the render check shows every state with it).
struct DocsSyncStripView: View {
    let state: DocsSyncState?
    let lastCommit: DocsSyncStatus.Commit?
    var folder = DocsSettings.defaultFolder
    var folderPath = DocsSettings.defaultFolder
    var activity: ProjectDocsStore.SyncActivity?
    var publishError: String?
    var onPublish: () -> Void = {}
    var onCommit: () -> Void = {}
    var onDismissPublishError: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
                HStack(spacing: AppShellTokens.paddingM) {
                    if let state {
                        Image(systemName: Self.icon(state))
                            .scaledFont(.system(size: 12, weight: .medium))
                            .foregroundStyle(Self.tint(state))
                        Text(Self.title(state))
                            .scaledFont(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            // Ahead of the last commit's line, but never wider than the panel: a
                            // fixed size here held every docs page in a narrow panel at ~310 pt.
                            .layoutPriority(1)
                            .help(Self.explanation(state, folder: folder, folderPath: folderPath) ?? Self.title(state))
                    } else {
                        Text("Reading the docs branch…")
                            .scaledFont(.system(size: 12))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                    }
                    if let lastCommit {
                        Text("·").foregroundStyle(AppShellTokens.tertiaryInk)
                        Text("Last commit \(Self.when(lastCommit.date)): \(lastCommit.subject)")
                            .scaledFont(.system(size: 12))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help("\(lastCommit.subject)\n\(lastCommit.hash.prefix(8)) · \(lastCommit.date.formatted(date: .abbreviated, time: .standard))")
                    }
                    Spacer(minLength: AppShellTokens.paddingM)
                    if activity != nil { ProgressView().controlSize(.small) }
                    if state == .notPublished {
                        Button("Publish", action: onPublish)
                            .buttonStyle(.borderedProminent)
                            .fixedSize()
                            .help("git push -u origin refs/heads/\(ProjectDocs.branch). Never forced. After it, every docs commit is pushed.")
                    }
                    Button(Self.commitLabel(state), action: onCommit)
                        .fixedSize()
                        .help("Commit what changed in the docs folder now, without waiting for it to go quiet, and push when the branch is published.")
                }
                .controlSize(.small)
                .disabled(activity != nil)
                if let state, let explanation = Self.explanation(state, folder: folder, folderPath: folderPath), Self.showsExplanation(state) {
                    detail(explanation, monospaced: Self.isGitText(state))
                }
                if let publishError {
                    HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
                        detail("Publish failed: \(publishError)", monospaced: true)
                        Spacer(minLength: 0)
                        Button(action: onDismissPublishError) {
                            Image(systemName: "xmark").scaledFont(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .help("Dismiss")
                    }
                }
            }
            .padding(.horizontal, AppShellTokens.paddingXL)
            .padding(.vertical, AppShellTokens.paddingM)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private func detail(_ text: String, monospaced: Bool) -> some View {
        Text(text)
            .scaledFont(.system(size: 11, design: monospaced ? .monospaced : .default))
            .foregroundStyle(AppShellTokens.secondaryInk)
            .textSelection(.enabled)
            .lineLimit(6)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Wording

    static func title(_ state: DocsSyncState) -> String {
        switch state {
        case .held: return "Commits paused"
        case .commitFailed: return "Not committed"
        case .noRemote: return "No remote"
        case .notPublished: return "Not published"
        case .pushFailed: return "Push failed"
        case .waiting(let ahead, _): return "\(ahead) commit\(ahead == 1 ? "" : "s") not pushed yet"
        case .pushed(let upstream): return "Pushed to \(upstream)"
        }
    }

    /// The line under the strip's first row (or its tooltip): git's own words for a failure.
    static func explanation(_ state: DocsSyncState, folder: String, folderPath: String) -> String? {
        switch state {
        case .held(.mainCheckoutTracksFolder):
            return "The main checkout is on a branch that still tracks \(folder)/, so git wrote that branch's old copy over the docs. Switch the main checkout back and the docs return."
        case .held(.notOnDocsBranch):
            return "\(folderPath) is not on the \(ProjectDocs.branch) branch."
        case .commitFailed(let reason), .pushFailed(let reason):
            return reason
        case .noRemote:
            return "This repository has no origin, so the docs stay on this Mac."
        case .notPublished:
            return "\(ProjectDocs.branch) is only on this Mac. Publish pushes it to origin; from then on every docs commit is pushed."
        case .waiting(_, let upstream):
            return "The next docs commit, or Push now, sends them to \(upstream)."
        case .pushed:
            return nil
        }
    }

    static func showsExplanation(_ state: DocsSyncState) -> Bool {
        switch state {
        case .held, .commitFailed, .pushFailed, .notPublished: return true
        case .noRemote, .waiting, .pushed: return false
        }
    }

    static func isGitText(_ state: DocsSyncState) -> Bool {
        switch state {
        case .commitFailed, .pushFailed: return true
        default: return false
        }
    }

    static func commitLabel(_ state: DocsSyncState?) -> String {
        switch state {
        case .pushFailed: return "Retry push"
        case .waiting: return "Push now"
        default: return "Commit now"
        }
    }

    static func icon(_ state: DocsSyncState) -> String {
        switch state {
        case .held: return "pause.circle"
        case .commitFailed, .pushFailed: return "exclamationmark.triangle"
        case .noRemote: return "internaldrive"
        case .notPublished: return "arrow.up.circle"
        case .waiting: return "arrow.up.circle.dotted"
        case .pushed: return "checkmark.circle"
        }
    }

    static func tint(_ state: DocsSyncState) -> Color {
        switch state {
        case .held, .commitFailed, .pushFailed, .notPublished: return AppShellTokens.warningDot
        case .noRemote, .waiting: return AppShellTokens.secondaryInk
        case .pushed: return AppShellTokens.successDot
        }
    }

    /// "14:32" today, else "12 Nov, 14:32": never goes stale the way "3 minutes ago" would.
    static func when(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return "today " + date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "yesterday " + date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}
