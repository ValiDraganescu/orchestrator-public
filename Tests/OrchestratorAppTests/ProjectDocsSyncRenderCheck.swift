import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI
import XCTest
@testable import Orchestrator

/// A headless look at the docs status strip in every sync state and at the post-migration
/// notice with its leftovers, light and dark, at 900pt and wide.
///
/// Opt-in; it makes its own throwaway repository (never a real project):
///
///     ORC_DOCS_SYNC_SHOTS_OUT=<folder for the PNGs> ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest \
///     swift test --filter ProjectDocsSyncRenderCheck
@MainActor
final class ProjectDocsSyncRenderCheck: XCTestCase {
    private static let wide = NSSize(width: 1760, height: 1000)
    private static let narrow = NSSize(width: 900, height: 700)

    func testRendersTheStripAndTheLeftoversNotice() async throws {
        guard let out = ProcessInfo.processInfo.environment["ORC_DOCS_SYNC_SHOTS_OUT"] else {
            throw XCTSkip("set ORC_DOCS_SYNC_SHOTS_OUT")
        }
        let stage = try Stage(output: URL(fileURLWithPath: out, isDirectory: true))
        defer { stage.finish() }

        // MARK: The strip, one row per state

        for (name, size) in [("wide", NSSize(width: 1400, height: 1150)), ("900", NSSize(width: 900, height: 1150)), ("640", NSSize(width: 640, height: 1250))] {
            stage.show(StripGallery(), size: size)
            await stage.shot("strip-states-\(name)-light", appearance: .aqua)
            await stage.shot("strip-states-\(name)-dark", appearance: .darkAqua)
        }

        // MARK: A migrated project: the notice with leftovers over the real page, the real strip under it

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orc-docs-sync-render-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repo = scratch.appendingPathComponent("shop", isDirectory: true)
        try Self.makeLegacyProject(repo)
        let store = ProjectDocsStore(checkout: DocsCheckout(git: DocsGit(logDirectory: scratch.appendingPathComponent("logs").path)),
                                     settingsDirectory: scratch.appendingPathComponent("settings"), refreshesOnActivate: false)
        let project = RootProject(cwd: repo.path, customTitle: "shop", defaultBranch: "main")
        project.refreshIsGitRepo()
        let model = HarnessModel(page: .features)
        stage.show(HarnessRoot(project: project, model: model).environmentObject(store), size: Self.wide)
        await stage.wait("the project reads legacy") { store.states[project.id] == .legacyFolderOnMain }
        await store.migrate(DocsProject(project))
        XCTAssertNil(store.errors[project.id], store.errors[project.id] ?? "")
        await stage.wait("the leftovers are in") { store.leftovers[project.id] != nil }
        await stage.wait("the strip has its status") { store.syncs[project.id] != nil }
        let left = try XCTUnwrap(store.leftovers[project.id])
        stage.note("leftovers: \(left.readers.count) readers, \(left.mentions.count) mention files, imports \(left.imports), skill \(String(describing: left.supervisorSkill)), strip \(String(describing: store.syncState(of: project.id)))")
        XCTAssertEqual(left.readers.count, 3)
        XCTAssertEqual(store.syncState(of: project.id), .notPublished)

        await stage.shot("migrated-notice-wide-light", appearance: .aqua)
        await stage.shot("migrated-notice-wide-dark", appearance: .darkAqua)
        stage.show(HarnessRoot(project: project, model: model).environmentObject(store), size: Self.narrow)
        await stage.shot("migrated-notice-900-light", appearance: .aqua)
        await stage.shot("migrated-notice-900-dark", appearance: .darkAqua)

        // The same leftovers unfolded (Show files), as the notice alone.
        stage.show(DocsLeftoversView(leftovers: left, expanded: true).frame(maxHeight: .infinity, alignment: .top), size: Self.narrow)
        await stage.shot("leftovers-unfolded-900-light", appearance: .aqua)
        stage.show(DocsLeftoversView(leftovers: left, expanded: true).frame(maxHeight: .infinity, alignment: .top), size: Self.wide)
        await stage.shot("leftovers-unfolded-wide-dark", appearance: .darkAqua)
        stage.show(HarnessRoot(project: project, model: model).environmentObject(store), size: Self.narrow)

        // The other pages carry the same strip.
        model.page = .knowledge
        await stage.shot("knowledge-with-strip-900-light", appearance: .aqua)
        model.page = .issues
        await stage.shot("issues-with-strip-900-dark", appearance: .darkAqua)

        // Publish to the local bare remote: the strip turns to pushed.
        store.dismissMigration(project.id)
        store.dismissLeftovers(project.id)
        await store.publish(project.id)
        XCTAssertNil(store.publishErrors[project.id], store.publishErrors[project.id] ?? "")
        XCTAssertEqual(store.syncState(of: project.id), .pushed(upstream: "origin/project-docs"))
        model.page = .features
        await stage.shot("published-900-light", appearance: .aqua)
        stage.show(HarnessRoot(project: project, model: model).environmentObject(store), size: Self.wide)
        await stage.shot("published-wide-dark", appearance: .darkAqua)
    }

    // MARK: - The gallery

    private struct StripGallery: View {
        private static let commit = DocsSyncStatus.Commit(
            hash: "4f2a9c1e77aa0b1c", date: Date().addingTimeInterval(-9 * 60),
            subject: "docs: features/analytics-v3/tasks.md, features/analytics-v3/decisions.md, knowledge/INDEX.md (+4 more)")
        private static let old = DocsSyncStatus.Commit(hash: "9b1d0c3e55aa0b1c", date: Date().addingTimeInterval(-9 * 86400), subject: "docs: set up project docs")
        private static let pushError = """
        fatal: unable to access 'https://github.com/acme/shop.git/': Could not resolve host: github.com
        """
        private static let rejected = """
        To github.com:acme/shop.git
         ! [rejected]        project-docs -> project-docs (fetch first)
        error: failed to push some refs to 'github.com:acme/shop.git'
        hint: Updates were rejected because the remote contains work that you do not have locally.
        """

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    row("No remote", DocsSyncStripView(state: .noRemote, lastCommit: Self.old))
                    row("Not published", DocsSyncStripView(state: .notPublished, lastCommit: Self.commit))
                    row("Publishing", DocsSyncStripView(state: .notPublished, lastCommit: Self.commit, activity: .publishing))
                    row("Publish refused", DocsSyncStripView(state: .notPublished, lastCommit: Self.commit, publishError: Self.rejected))
                    row("Pushed", DocsSyncStripView(state: .pushed(upstream: "origin/project-docs"), lastCommit: Self.commit))
                    row("Waiting", DocsSyncStripView(state: .waiting(ahead: 3, upstream: "origin/project-docs"), lastCommit: Self.commit))
                    row("Push failed", DocsSyncStripView(state: .pushFailed(Self.pushError), lastCommit: Self.commit))
                    row("Held: main checkout tracks the folder", DocsSyncStripView(state: .held(.mainCheckoutTracksFolder), lastCommit: Self.commit))
                    row("Held: not on the docs branch", DocsSyncStripView(state: .held(.notOnDocsBranch), lastCommit: Self.commit,
                                                                           folderPath: "~/git/dev/shop/project-docs"))
                    row("Commit failed", DocsSyncStripView(state: .commitFailed("git commit: fatal: Unable to create '.git/worktrees/project-docs/index.lock': File exists."),
                                                           lastCommit: Self.commit))
                    row("Reading", DocsSyncStripView(state: nil, lastCommit: nil))
                }
                .padding(16)
            }
            .background(Color(nsColor: .windowBackgroundColor), in: Rectangle())
        }

        private func row<V: View>(_ label: String, _ strip: V) -> some View {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).scaledFont(.system(size: 10, weight: .semibold)).foregroundStyle(AppShellTokens.tertiaryInk)
                strip.overlay(Rectangle().stroke(AppShellTokens.cardStroke, lineWidth: 0.5))
            }
        }
    }

    // MARK: - The repository

    /// A project shaped like one before its docs moved: `main` tracks docs/, the code reads
    /// a design file from three places, CLAUDE.md imports the index, the old skill is there.
    private static func makeLegacyProject(_ repo: URL) throws {
        let fm = FileManager.default
        func write(_ path: String, _ text: String) throws {
            let file = repo.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        func git(_ arguments: String...) throws { _ = try ProjectDocsRenderCheck.git(arguments, in: repo.path) }
        try git("init", "-q", "-b", "main")
        try git("config", "user.email", "tests@example.com")
        try git("config", "user.name", "Tests")
        try git("config", "commit.gpgsign", "false")
        try write("docs/features/analytics-v3/feature.md", "# Analytics v3\n\n**Started**: 2026-10-02\n**Status**: Building\n\nGoals, alerts and a monthly report.\n")
        try write("docs/features/analytics-v3/tasks.md", "# Tasks\n\n| ID | Task | State |\n|---|---|---|\n| T1 | Goals API | Done |\n| T2 | Report email | Doing |\n")
        try write("docs/features/analytics-v3/design/shared.js", "var fixture = {};\n")
        try write("docs/features/checkout/feature.md", "# Checkout\n\n**Started**: 2026-09-12\n**Status**: Done 2026-09-30\n\nOne page checkout.\n")
        try write("docs/knowledge/releases.md", "---\nsummary: How a release is cut.\narea: ops\n---\n# Releases\n\nSee [deploys](deploys.md).\n")
        try write("docs/knowledge/deploys.md", "---\nsummary: How a deploy runs.\narea: ops\n---\n# Deploys\n\nAfter a [release](releases.md).\n")
        try write("docs/knowledge/INDEX.md", "# Knowledge base\n")
        try write("docs/issues/tasks.md", "# Issues\n\n| ID | Title | Severity | State | Area | Needs | Done when | Worker | Tags |\n|---|---|---|---|---|---|---|---|---|\n| I-12 | Report email shows UTC | minor | Open | analytics | - | Local time | - | severity:minor |\n")
        try write("CLAUDE.md", "# Shop\n\n`docs/knowledge/` is what this project knows about itself.\nSearch it: `node .claude/skills/supervisor/app/kb.mjs search <words>`.\n\n@docs/knowledge/INDEX.md\n")
        try write(".claude/skills/supervisor/SKILL.md", "Features live in docs/features/<feature>/.\n")
        try write(".claude/skills/supervisor/app/kb.mjs", "export const dir = \"docs/knowledge/\";\n")
        try write(".claude/skills/supervisor/app/server.mjs", "// the Feature Management App\n")
        try write("scripts/check.sh", "#!/bin/bash\nstep \"supervisor: app tests\" in_dir .claude/skills/supervisor/app node --test\nstep \"knowledge\" node .claude/skills/supervisor/app/kb.mjs check\n")
        try write("CMS/src/lib/analytics/fixture-site.test.ts", "vm.runInContext(readFileSync(new URL(\"../../../../docs/features/analytics-v3/design/shared.js\", import.meta.url), \"utf8\"), context);\n")
        try write("ProjectManager/src/lib/analytics/dashboard-v3.test.ts", "vm.runInContext(readFileSync(new URL(\"../../../../docs/features/analytics-v3/design/shared.js\", import.meta.url), \"utf8\"), context);\n")
        try write("ProjectManager/src/lib/analytics/design-fixture.ts", "vm.runInContext(readFileSync(new URL(\"../../../../docs/features/analytics-v3/design/shared.js\", import.meta.url), \"utf8\"), context);\n")
        for index in 1...14 {
            try write("CMS/src/admin-loaders/admin/settings/page-\(index).ts", "/** Settings page \(index) (docs/features/analytics-v3/contract.md §\(index)). */\nexport const page = \(index);\n")
        }
        try write("CMS/README.md", "How the CMS works is in the [knowledge base](../docs/knowledge/INDEX.md).\n")
        try write(".github/workflows/deploy.yml", "# Release, then deploy (docs/knowledge/releases.md)\nname: Deploy\n")
        try git("add", "-A")
        try git("commit", "-q", "-m", "the shop, with its docs under docs/")
        let remote = repo.deletingLastPathComponent().appendingPathComponent("shop-remote.git")
        _ = try ProjectDocsRenderCheck.git(["init", "-q", "--bare", remote.path], in: repo.deletingLastPathComponent().path)
        try git("remote", "add", "origin", remote.path)
    }
}
