import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPullRequests

/// Board 2's right pane: the reviewer terminal — the review's session,
/// found through `TerminalStore` by `review.sessionID`, mounted with the
/// same `TerminalContainer` the Projects tab uses (reparented, never
/// recreated). Visible only while the tab is current so a hidden
/// reviewer neither redraws nor takes drops. A reviewer that rehydrated
/// paused (app relaunch) is resumed in place through `onResume` the
/// moment the pane is visible. Detached: "Reviewer closed".
struct ReviewerPane: View {
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var state: AppState
    let review: ReviewRecord
    let isVisible: Bool
    /// `store.resumeReviewer(review:)` behind the owner's error handling.
    let onResume: () -> Void
    let onStartAgain: () -> Void
    let onShowInProjects: (TerminalSession) -> Void

    private var session: TerminalSession? {
        guard let id = review.sessionID else { return nil }
        return store.findSession(id)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let session {
                ReviewerTerminal(session: session, isVisible: isVisible, onResume: onResume)
            } else {
                detached
            }
        }
        .background(AppShellTokens.contentBackground, in: Rectangle())
    }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Text("Reviewer")
                .scaledFont(.system(size: 12, weight: .bold))
            Chip(label: [review.engine.label, review.agent, review.model, review.effort].compactMap { $0 }.joined(separator: " · "),
                 color: .blue, size: .compact)
                .lineLimit(1)
            if let session {
                ReviewerLivePill(session: session)
            } else {
                Chip(label: "detached", color: GitColors.modified, icon: "circle.fill", size: .compact)
            }
            Spacer()
            if let session {
                Button("Show in Projects") { onShowInProjects(session) }
                    .buttonStyle(.link)
                    .scaledFont(.system(size: 11))
                    .help("The same session, as a tab of its project")
            }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private var detached: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "terminal")
                .scaledFont(.system(size: 26, weight: .light))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text("Reviewer closed")
                .scaledFont(.system(size: 13, weight: .semibold))
            Text("The findings and the draft are kept. Start the reviewer again to keep discussing, or compose the review from what is here.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            Button("Start again", action: onStartAgain)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Observes the session so the pill tracks `isRunning` / activity.
private struct ReviewerLivePill: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        if session.isRunning {
            Chip(label: session.activity.needsInput ? "waiting for you" : "running", color: session.activity.needsInput ? GitColors.modified : GitColors.added, icon: "circle.fill", size: .compact)
        } else {
            Chip(label: "paused", color: .secondary, icon: "pause.fill", size: .compact)
        }
    }
}

/// The terminal itself in its own view so `@ObservedObject` re-renders
/// when the resume populates `session.view`. A paused session (no view,
/// not running) is resumed from `.task` as soon as the pane is visible:
/// an event path, never `body`.
private struct ReviewerTerminal: View {
    @ObservedObject var session: TerminalSession
    let isVisible: Bool
    let onResume: () -> Void

    private var isPaused: Bool { session.view == nil && !session.isRunning && !session.isExternal }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Terminal ·")
                MonoText("\(session.displayTitle) · \(session.worktreePath ?? session.cwd ?? "")", size: 10)
                    .truncationMode(.middle)
                Spacer()
                Text("⌘F find")
            }
            .scaledFont(.system(size: 10))
            .foregroundStyle(AppShellTokens.secondaryInk)
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, 4)
            Divider()
            if session.isExternal {
                Text("Running in an external terminal")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isPaused {
                VStack(spacing: AppShellTokens.paddingM) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Resuming the reviewer…")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TerminalContainer(session: session, isVisible: isVisible)
                    .terminalSheet()
                    .padding(AppShellTokens.paddingS)
            }
        }
        .task(id: isVisible) {
            guard isVisible, isPaused else { return }
            onResume()
        }
    }
}

#Preview("Detached") {
    var detached = PullRequestsMockData.review
    detached.sessionID = nil
    detached.status = .detached
    return ReviewerPane(review: detached, isVisible: true, onResume: {}, onStartAgain: {}, onShowInProjects: { _ in })
        .environmentObject(TerminalStore())
        .environmentObject(AppState())
        .frame(width: 440, height: 600)
}
