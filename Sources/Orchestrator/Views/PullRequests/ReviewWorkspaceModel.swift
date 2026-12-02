import Foundation
import OrchestratorShared
import OrchestratorCore
import SwiftUI
import OrchestratorPullRequests
import OrchestratorSyntax

/// Per-review cache of what the workspace and the compose screen read
/// from the review's worktree: the changed paths and one `FileDiff` per
/// file. Loads run from event paths (`.task`, clicks), never from `body`.
@MainActor
final class ReviewWorkspaceModel: ObservableObject {
    let reviewID: String

    @Published private(set) var files: [PullRequestFile] = []
    @Published private(set) var filesLoaded = false
    @Published private(set) var filesError: String?
    @Published private(set) var loadingFiles = false

    @Published private(set) var diffs: [String: FileDiff] = [:]
    @Published private(set) var layouts: [String: DiffLayout] = [:]
    /// Changed files with every unchanged line too ("Whole file"), loaded
    /// on demand; `layouts` stays the changes-only one findings anchor on.
    @Published private(set) var wholeLayouts: [String: DiffLayout] = [:]
    @Published private(set) var diffErrors: [String: String] = [:]
    @Published private(set) var loadingPaths: Set<String> = []

    init(reviewID: String) {
        self.reviewID = reviewID
    }

    func loadFiles(store: PullRequestStore, review: ReviewRecord, force: Bool = false) async {
        guard force || (!filesLoaded && !loadingFiles) else { return }
        loadingFiles = true
        defer { loadingFiles = false }
        do {
            files = try await store.changedPaths(review: review)
            filesError = nil
        } catch {
            filesError = Self.describe(error)
        }
        filesLoaded = true
    }

    /// Every changed file's diff in one git call, laid out and highlighted
    /// in the background, so opening any of them is instant. Skipped past
    /// `preloadLimit` files (a vendored-dependency bump): those still load
    /// one by one on open. Logs how long it took (`pull-requests: preloaded`).
    func preloadDiffs(store: PullRequestStore, review: ReviewRecord) async {
        guard !preloaded, files.count <= Self.preloadLimit, !files.isEmpty else { return }
        preloaded = true
        let started = Date()
        do {
            let all = try await store.diffAll(review: review)
            let laidOut = await Task.detached(priority: .utility) { () -> [String: DiffLayout] in
                var out: [String: DiffLayout] = [:]
                for (path, diff) in all { out[path] = DiffLayout(diff: diff) }
                return out
            }.value
            var added = 0
            for (path, diff) in all where diffs[path] == nil {
                diffs[path] = diff
                layouts[path] = laidOut[path]
                diffErrors[path] = nil
                added += 1
            }
            let toColor = Array(layouts.values)
            let diffTime = Date().timeIntervalSince(started)
            await Task.detached(priority: .utility) {
                for layout in toColor { DiffHighlights.shared.prewarm(layout) }
            }.value
            preloadSeconds = Date().timeIntervalSince(started)
            Log.info(String(format: "pull-requests: preloaded %d diffs (%d new) in %.0f ms, highlighted by %.0f ms", all.count, added, diffTime * 1000, preloadSeconds! * 1000))
        } catch {
            preloaded = false
            Log.info("pull-requests: preload failed, files load on open: \(Self.describe(error))")
        }
    }

    /// Past this many changed files the workspace loads diffs on open.
    static let preloadLimit = 400
    private var preloaded = false
    /// How long the last preload took, diffs and colors (nil until one ran).
    private(set) var preloadSeconds: Double?

    func loadDiff(store: PullRequestStore, review: ReviewRecord, path: String, force: Bool = false) async {
        guard force || (diffs[path] == nil && !loadingPaths.contains(path)) else { return }
        loadingPaths.insert(path)
        defer { loadingPaths.remove(path) }
        do {
            let diff = try await store.diff(review: review, path: path)
            diffs[path] = diff
            layouts[path] = DiffLayout(diff: diff)
            diffErrors[path] = nil
        } catch {
            diffErrors[path] = Self.describe(error)
        }
    }

    /// A changed file's diff with the whole file as context.
    func loadWholeDiff(store: PullRequestStore, review: ReviewRecord, path: String, force: Bool = false) async {
        guard force || wholeLayouts[path] == nil else { return }
        loadingPaths.insert(path)
        defer { loadingPaths.remove(path) }
        do {
            let diff = try await store.diff(review: review, path: path, wholeFile: true)
            let layout = await Task.detached(priority: .userInitiated) { () -> DiffLayout in
                let layout = DiffLayout(diff: diff)
                DiffHighlights.shared.prewarm(layout)
                return layout
            }.value
            wholeLayouts[path] = layout
        } catch {
            diffErrors[path] = Self.describe(error)
        }
    }

    /// "Open any file…": the whole file at the head shown as one context
    /// hunk, so the diff pane can select lines and anchor findings in it.
    func loadWholeFile(store: PullRequestStore, review: ReviewRecord, path: String) async {
        loadingPaths.insert(path)
        defer { loadingPaths.remove(path) }
        do {
            let text = try await store.fileContents(review: review, path: path)
            let lines = text.components(separatedBy: "\n").enumerated().map { i, t in
                FileDiff.Line(kind: .context, oldNumber: i + 1, newNumber: i + 1, text: t)
            }
            let diff = FileDiff(path: path, hunks: [FileDiff.Hunk(header: "whole file at the PR head", lines: lines)])
            diffs[path] = diff
            layouts[path] = DiffLayout(diff: diff)
            diffErrors[path] = nil
        } catch {
            diffErrors[path] = Self.describe(error)
        }
    }

    /// The file column's tree of the review's worktree, one per review so
    /// its expanded folders stay when you come back.
    private var tree: FileTreeModel?

    func fileTree(root: String) -> FileTreeModel {
        if let tree, tree.rootPath == root { return tree }
        let tree = FileTreeModel(rootPath: root)
        self.tree = tree
        return tree
    }

    /// Previews and tests: seed without a store.
    func seed(files: [PullRequestFile], diffs: [FileDiff]) {
        self.files = files
        filesLoaded = true
        for d in diffs {
            self.diffs[d.path] = d
            layouts[d.path] = DiffLayout(diff: d)
        }
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
