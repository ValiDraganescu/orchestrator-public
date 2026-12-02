import Foundation
import OrchestratorShared

/// Where each project's docs folder is, as the agent launch path sees it.
///
/// Project docs (`OrchestratorProjectDocs`) keep ONE checkout of a project's
/// docs; an agent in a worktree edits the files there. A launch must tell the
/// agent the folder (`AgentDocsPrompt`) and let it write there (`--add-dir`),
/// but finding out whether the docs are set up takes git calls, which never
/// run on a launch path. So `OrchestratorProjectDocs` (`DocsStateCache`)
/// writes the answer here whenever it learns it, and a launch only reads it.
///
/// The map is kept in `<App Support>/project-docs/ready-folders.json`, so the
/// first launches after an app start have it before anything refreshed. Under
/// XCTest the default file is a temporary one.
public enum AgentDocsFolders {
    /// Guards the map. `path(projectID:)` takes it on main once per tool call of every
    /// agent (knowledge base analytics), so it is never held across a file write.
    private static let lock = NSLock()
    /// One writer of the file at a time; never taken by a reader.
    private static let saveLock = NSLock()
    nonisolated(unsafe) private static var folders: [UUID: String]?
    nonisolated(unsafe) private static var storage: URL?
    nonisolated(unsafe) private static var launchObserver: (@Sendable (Launch) -> Void)?

    /// One agent launch that asked for its project's docs folder.
    public struct Launch: Sendable {
        public let project: UUID
        /// The terminal being launched.
        public let session: UUID?
        /// The folder the launch was given (its prompt carries the docs block); nil when none.
        public let folder: String?

        public init(project: UUID, session: UUID?, folder: String?) {
            self.project = project
            self.session = session
            self.folder = folder
        }
    }

    /// `<App Support>/<namespace>/project-docs/ready-folders.json`.
    public static func defaultStorageURL() -> URL {
        // A test run never writes the operator's map.
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory.appendingPathComponent("orc-tests-ready-folders-\(getpid()).json")
        }
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("project-docs", isDirectory: true)
            .appendingPathComponent("ready-folders.json")
    }

    /// Tests point the map at a temp file; nil goes back to App Support.
    /// Forgets what was loaded.
    public static func useStorage(_ url: URL?) {
        lock.lock(); defer { lock.unlock() }
        storage = url
        folders = nil
    }

    /// Called after every launch that asked for a project's folder, off the
    /// caller's path: `OrchestratorProjectDocs` refreshes the state there, so
    /// a stale answer is right by the next launch, and knowledge base
    /// analytics record the index the launch carried.
    public static func onLaunch(_ observer: (@Sendable (Launch) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        launchObserver = observer
    }

    /// The project's docs folder when its docs are ready; nil clears it.
    public static func set(projectID: UUID, path: String?) {
        lock.lock()
        var all = loaded()
        guard all[projectID] != path else {
            lock.unlock()
            return
        }
        all[projectID] = path
        folders = all
        lock.unlock()
        // The file is written outside the map's lock, so a reader never waits for the
        // disk. Writers queue here, and each writes the map as it is when its turn comes,
        // so the file ends as the latest map whatever order they arrive in.
        saveLock.lock(); defer { saveLock.unlock() }
        lock.lock()
        let latest = loaded()
        let url = storage ?? defaultStorageURL()
        lock.unlock()
        save(latest, to: url)
    }

    /// The cached folder, whether or not it is still there.
    public static func path(projectID: UUID) -> String? {
        lock.lock(); defer { lock.unlock() }
        return loaded()[projectID]
    }

    /// What a launch uses: the cached folder when it still looks like the docs
    /// checkout (a `.git` file inside: one `stat`, no git). Tells the observer,
    /// with the terminal being launched (`session`).
    public static func launchFolder(projectID: UUID, session: UUID? = nil) -> String? {
        lock.lock()
        let path = loaded()[projectID]
        let observer = launchObserver
        lock.unlock()
        let folder = path.flatMap { path -> String? in
            var isDirectory: ObjCBool = false
            let marker = (path as NSString).appendingPathComponent(".git")
            guard FileManager.default.fileExists(atPath: marker, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
            return path
        }
        if let observer {
            let launch = Launch(project: projectID, session: session, folder: folder)
            DispatchQueue.global(qos: .utility).async { observer(launch) }
        }
        return folder
    }

    // Call with the lock held.
    private static func loaded() -> [UUID: String] {
        if let folders { return folders }
        var out: [UUID: String] = [:]
        if let data = try? Data(contentsOf: storage ?? defaultStorageURL()),
           let raw = try? JSONDecoder().decode([String: String].self, from: data) {
            for (key, value) in raw {
                if let id = UUID(uuidString: key) { out[id] = value }
            }
        }
        folders = out
        return out
    }

    private static func save(_ all: [UUID: String], to url: URL) {
        var raw: [String: String] = [:]
        for (id, path) in all { raw[id.uuidString] = path }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(raw) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// The block every agent launch gets when the project's docs are ready: where
/// the one docs folder is, the rules for editing it, and the knowledge base
/// index.
public enum AgentDocsPrompt {
    /// The most of `knowledge/INDEX.md` a launch carries (UTF-16 units).
    public static let indexLimit = 6000

    private static let lock = NSLock()
    nonisolated(unsafe) private static var carried: [String: String] = [:]

    /// The index text the latest block for this docs folder carried (cut at
    /// `indexLimit` like the block); nil when it carried none. Knowledge base
    /// analytics count its documents after a launch, without reading the file again.
    public static func carriedIndex(docsFolder: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return carried[docsFolder]
    }

    /// How many documents an index lists: its `- [title](slug.md)` lines.
    public static func documentCount(index: String) -> Int {
        index.split(separator: "\n").reduce(0) { $1.hasPrefix("- [") ? $0 + 1 : $0 }
    }

    public static func block(docsFolder: String) -> String {
        var lines = [
            "# Project docs",
            "",
            "This project's docs (feature folders, knowledge base, Issues tracker) live in ONE folder, shared by every checkout and worktree:",
            "",
            "    \(docsFolder)",
            "",
            "- Read and edit the docs only there, by absolute path, with your ordinary file tools. A copy of these files inside your worktree (an old `docs/features`, `docs/knowledge`, `docs/issues`), if any, is stale: never read or edit it.",
            "- Never run git in that folder. The app commits every change to the `project-docs` branch on its own.",
            "- Layout: `project.md` (the project's profile), `features/<feature>/`, `knowledge/<slug>.md`, `issues/`.",
            "- `docs_info` gives the paths; `docs_feature_*`, `docs_kb_*`, `docs_issues`, `docs_comments` list, search and create; `docs_project_tree` lists the project's pages with the features that mention each; `docs_kb_usage` shows what an agent searched and opened in the knowledge base. Everything else is a plain file edit.",
            "- To see a docs page (a design screen, `how-it-works.html`, a `.md`), call `docs_page_shot`: your own browser shows it unstyled.",
            "- Before working on an area, read the knowledge base documents about it (`docs_kb_search`, `docs_kb_show`).",
        ]
        let indexPath = (docsFolder as NSString).appendingPathComponent("knowledge/INDEX.md")
        let index = (try? String(contentsOfFile: indexPath, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var shown: String?
        if !index.isEmpty {
            lines += ["", "## Knowledge base index (`knowledge/INDEX.md`)", ""]
            if index.utf16.count > indexLimit {
                shown = clip(index, indexLimit)
                lines.append(shown ?? "")
                lines += ["", "(The index is longer than this. Find the rest with `docs_kb_search`.)"]
            } else {
                shown = index
                lines.append(index)
            }
        }
        lock.lock()
        carried[docsFolder] = shown
        lock.unlock()
        return lines.joined(separator: "\n")
    }

    /// The project's prompt extension with the docs block after it; nil when
    /// there is neither.
    public static func extended(_ promptExtension: String?, docsFolder: String?) -> String? {
        let parts = [promptExtension, docsFolder.map(block(docsFolder:))].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    // Cuts at the last whole line inside the limit.
    private static func clip(_ text: String, _ limit: Int) -> String {
        var out = ""
        var used = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let cost = line.utf16.count + 1
            if used + cost > limit { break }
            out += line + "\n"
            used += cost
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
