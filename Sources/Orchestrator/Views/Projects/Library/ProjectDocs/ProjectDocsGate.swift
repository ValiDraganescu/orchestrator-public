import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// Wraps each docs page (Features, Knowledge, Issues): the page when the project's docs are
/// ready, else the screen that sets them up or moves a tracked `docs/` to `project-docs`.
/// Git runs in `ProjectDocsStore`, started from `.task` and the buttons, never from `body`.
struct ProjectDocsGate<Page: View>: View {
    @ObservedObject var project: RootProject
    let page: ProjectDocsPage
    /// A followed link belongs to another docs page: show that Library item.
    var onShow: (ProjectDocsPage) -> Void = { _ in }
    /// The page, given the docs folder.
    @ViewBuilder var content: (URL) -> Page
    @EnvironmentObject private var store: ProjectDocsStore

    var body: some View {
        Group {
            if !project.isGitRepo {
                EmptyState(icon: "books.vertical", iconSize: 40, iconColor: Color.secondary.opacity(0.5),
                           title: "Project docs need a git repository",
                           message: "The docs live on their own branch, \(ProjectDocs.branch). This project is not a git repository.") { EmptyView() }
            } else {
                switch store.states[project.id] {
                case nil:
                    VStack(spacing: AppShellTokens.paddingL) {
                        ProgressView().controlSize(.small)
                        Text("Looking for the project's docs…")
                            .scaledFont(.system(size: 12))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                    }
                case .notSetUp:
                    ProjectDocsSetUpScreen(project: project, page: page, store: store)
                case .legacyFolderOnMain:
                    ProjectDocsMigrateScreen(project: project, store: store)
                case .ready(let docs):
                    VStack(spacing: 0) {
                        ProjectDocsNotices(project: project, store: store)
                        content(docs)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        ProjectDocsSyncStrip(project: project, store: store)
                    }
                    .environment(\.openDocsLink, DocsLinkOpener { link in
                        if let target = ProjectDocsLinks.route(link, store: store), target != page { onShow(target) }
                    })
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentSheet()
        .padding(AppShellTokens.paddingM)
        .task(id: project.id) { store.refresh(DocsProject(project)) }
    }
}

/// Where the docs will be, as the operator reads it: `~/git/app/project-docs`.
@MainActor
enum ProjectDocsText {
    static func folderPath(_ project: RootProject, store: ProjectDocsStore) -> String {
        let path = (project.cwd as NSString).appendingPathComponent(store.folder(of: project.id))
        return (path as NSString).abbreviatingWithTildeInPath
    }

    static func defaultBranch(_ project: RootProject) -> String {
        project.defaultBranch.flatMap { $0.isEmpty ? nil : $0 } ?? "the default branch"
    }
}

/// No docs yet: one button sets them up.
private struct ProjectDocsSetUpScreen: View {
    @ObservedObject var project: RootProject
    let page: ProjectDocsPage
    @ObservedObject var store: ProjectDocsStore

    var body: some View {
        let busy = store.activity[project.id] != nil
        ProjectDocsCard(icon: "books.vertical", title: "\(page.title) needs the project's docs") {
            Text("Features, Knowledge and Issues are files on a branch of their own, so every agent and worktree reads and writes one copy.")
                .fixedSize(horizontal: false, vertical: true)
            ProjectDocsSteps(title: "Set up does this", steps: [
                "Creates the branch \(ProjectDocs.branch) with no code on it (or uses origin/\(ProjectDocs.branch) when the remote already has one).",
                "Checks it out as a git worktree at \(ProjectDocsText.folderPath(project, store: store)).",
                "Lists that folder in .git/info/exclude, so no code branch sees it.",
                "Adds features/, knowledge/ and issues/ and commits them on \(ProjectDocs.branch). Nothing is pushed.",
            ])
            ProjectDocsErrorBox(projectID: project.id, store: store)
            HStack(spacing: AppShellTokens.paddingL) {
                Button("Set up project docs") {
                    Task { await store.setUp(DocsProject(project)) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
                if busy { ProgressView().controlSize(.small) }
            }
        }
    }
}

/// The default branch still tracks `docs/`: one button moves it to `project-docs`.
private struct ProjectDocsMigrateScreen: View {
    @ObservedObject var project: RootProject
    @ObservedObject var store: ProjectDocsStore

    var body: some View {
        let busy = store.activity[project.id] != nil
        let legacy = DocsSettings.legacyFolder
        let branch = ProjectDocsText.defaultBranch(project)
        ProjectDocsCard(icon: "arrow.triangle.branch", title: "Move \(legacy)/ to the \(ProjectDocs.branch) branch") {
            Text("\(branch) tracks the project's docs under \(legacy)/, so every worktree has its own copy. Moving them gives the project one copy that every agent edits.")
                .fixedSize(horizontal: false, vertical: true)
            ProjectDocsSteps(title: "Exactly what happens", steps: [
                "The history of \(legacy)/ is copied to a new branch, \(ProjectDocs.branch) (git subtree split: every commit kept).",
                "ONE commit on \(branch) removes \(legacy)/. It is not pushed: push it when you are ready.",
                "\(ProjectDocs.branch) is checked out as a git worktree at \(ProjectDocsText.folderPath(project, store: store)), listed in .git/info/exclude.",
                "Files in \(legacy)/ that git does not track (shots/) move along.",
            ])
            ProjectDocsSteps(title: "It refuses, touching nothing, when", steps: [
                "the main checkout is not on \(branch);",
                "\(legacy)/ has uncommitted changes, or tracks files that are not docs;",
                "a branch named \(ProjectDocs.branch) exists, or a branch tracks files under \(store.folder(of: project.id))/.",
            ])
            ProjectDocsErrorBox(projectID: project.id, store: store)
            HStack(spacing: AppShellTokens.paddingL) {
                Button("Move \(legacy)/ to \(ProjectDocs.branch)") {
                    Task { await store.migrate(DocsProject(project)) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Splitting the history can take a minute on a long one.")
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
        }
    }
}

/// Over a ready page: what the last migrate did and what it left behind in the code.
/// A held or failed auto-commit is in the strip under the page (`ProjectDocsSyncStrip`).
private struct ProjectDocsNotices: View {
    @ObservedObject var project: RootProject
    @ObservedObject var store: ProjectDocsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let migration = store.migrations[project.id] {
                notice(icon: "checkmark.circle", tint: AppShellTokens.successDot, lines: migrationLines(migration)) {
                    store.dismissMigration(project.id)
                }
            }
            if let error = store.errors[project.id] {
                notice(icon: "exclamationmark.triangle", tint: AppShellTokens.warningDot, lines: [error]) {
                    store.dismissError(project.id)
                }
            }
            ProjectDocsLeftoversNotice(project: project, store: store)
        }
    }

    private func migrationLines(_ migration: DocsMigration) -> [String] {
        var lines = [
            "The docs are on \(ProjectDocs.branch) now. \(migration.defaultBranch) has one new commit that removes \(DocsSettings.legacyFolder)/ (\(migration.removalCommit.prefix(8))); it is not pushed.",
        ]
        if !migration.branchesStillTracking.isEmpty {
            lines.append("These branches still carry an old copy of \(DocsSettings.legacyFolder)/: \(migration.branchesStillTracking.joined(separator: ", ")). Merge \(migration.defaultBranch) into each to remove it.")
        }
        if let aside = migration.leftAside {
            lines.append("Some untracked files could not go back (the docs branch has files of the same name). They are in \(aside.path).")
        }
        return lines
    }

    private func notice(icon: String, tint: Color, lines: [String], dismiss: (() -> Void)?) -> some View {
        HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
            Image(systemName: icon)
                .scaledFont(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .scaledFont(.system(size: 12))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: AppShellTokens.paddingM)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark").scaledFont(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .help("Dismiss")
            }
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: Rectangle())
    }
}

// MARK: - Pieces

/// The set-up and migrate screens' layout: an icon, a title and a readable column.
private struct ProjectDocsCard<Content: View>: View {
    let icon: String
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXL) {
                Image(systemName: icon)
                    .scaledFont(.system(size: 30, weight: .light))
                    .foregroundStyle(AppShellTokens.tertiaryInk)
                Text(title)
                    .scaledFont(.system(size: 18, weight: .semibold))
                content()
                    .scaledFont(.system(size: 13))
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(AppShellTokens.paddingXXL * 2)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct ProjectDocsSteps: View {
    let title: String
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            Text(title)
                .scaledFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                    Text("\(index + 1).")
                        .monospacedDigit()
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                    Text(step)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppShellTokens.panelBackground, in: RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
    }
}

/// Why set up or migrate refused or failed, exactly as the checkout said it.
private struct ProjectDocsErrorBox: View {
    let projectID: UUID
    @ObservedObject var store: ProjectDocsStore

    var body: some View {
        if let error = store.errors[projectID] {
            HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(AppShellTokens.warningDot)
                Text(error)
                    .scaledFont(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(AppShellTokens.paddingXL)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppShellTokens.warningDot.opacity(0.10), in: RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
        }
    }
}
