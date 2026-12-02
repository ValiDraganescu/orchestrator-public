import Foundation

/// Reference to a subagent definition (`.claude/agents/<name>.md`).
public struct SubagentRef: Identifiable, Hashable, Codable, Sendable {
    public let url: URL
    public var id: URL { url }

    /// Filename stem. Use `displayName(parsedName:)` when you have the
    /// parsed frontmatter — filename is the fallback.
    public var name: String {
        url.deletingPathExtension().lastPathComponent
    }

    public var filename: String { url.lastPathComponent }
}

public struct SubagentSummary: Codable, Sendable {
    public var ref: SubagentRef
    public var projectPath: String
    public var modifiedAt: Date
    /// Frontmatter `name` if the file parsed cleanly; nil if malformed or
    /// unparseable. Sidebar shows the parsed name in preference to the
    /// filename stem.
    public var frontmatterName: String?
    /// Populated if `parse` failed — used by the sidebar to visibly flag
    /// broken definitions.
    public var parseError: String?
}

@MainActor
public final class SubagentStore: ObservableObject {
    public init() {}

    // MARK: - Paths

    /// `<projectRoot>/.claude/agents/`
    public func directory(inProject projectRoot: String) -> URL {
        URL(fileURLWithPath: projectRoot, isDirectory: true)
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("agents", isDirectory: true)
    }

    // MARK: - Filesystem watching
    //
    // `objectWillChange.send()` on in-process writes covers the sidebar
    // when Orchestrator itself mutates the directory. It does NOT fire
    // when an external process writes (git checkout, a bare editor, or
    // — critically — a Claude Code instance using Edit/Write directly
    // on the file instead of the `create_agent_md` MCP tool). The watch
    // closes that gap by poking `objectWillChange` whenever the kernel
    // reports a directory-level change.
    //
    // One watch per open `RootProject`, started from
    // `TerminalStore.onRootAdded` and torn down on `onRootRemoved`.

    private struct Watch {
        let source: any DispatchSourceFileSystemObject
        let fd: Int32
    }
    private var watches: [UUID: Watch] = [:]

    public func startWatching(projectID: UUID, projectRoot: String) {
        stopWatching(projectID: projectID)
        let dir = directory(inProject: projectRoot)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.objectWillChange.send()
            self?.scheduleRefresh(forProjectPath: projectRoot)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watches[projectID] = Watch(source: source, fd: fd)
    }

    public func stopWatching(projectID: UUID) {
        guard let w = watches.removeValue(forKey: projectID) else { return }
        w.source.cancel()
    }

    // MARK: - Listing (pure — safe to call from render)

    public func list(inProject projectRoot: String) -> [SubagentSummary] {
        Self.readFromDisk(dir: directory(inProject: projectRoot), projectRoot: projectRoot)
    }

    /// Hot path hoisted into a `nonisolated` static so async snapshot
    /// refresh can run it off the main actor.
    nonisolated private static func readFromDisk(dir: URL, projectRoot: String) -> [SubagentSummary] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else {
            return []
        }
        var summaries: [SubagentSummary] = []
        for item in items where item.pathExtension == "md" {
            let mod = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            let ref = SubagentRef(url: item)
            var summary = SubagentSummary(
                ref: ref,
                projectPath: projectRoot,
                modifiedAt: mod,
                frontmatterName: nil,
                parseError: nil
            )
            if let content = try? String(contentsOf: item, encoding: .utf8) {
                do {
                    let (parsed, _) = try SubagentFrontmatterParser.parse(content)
                    summary.frontmatterName = parsed.name
                } catch {
                    summary.parseError = error.localizedDescription
                }
            }
            summaries.append(summary)
        }
        summaries.sort { a, b in
            let an = a.frontmatterName ?? a.ref.name
            let bn = b.frontmatterName ?? b.ref.name
            return an < bn
        }
        return summaries
    }

    // MARK: - Snapshots (async cache, body-safe — see PRDStore for rationale)

    @Published public private(set) var snapshots: [String: [SubagentSummary]] = [:]
    @Published public private(set) var refreshing: Set<String> = []

    public func snapshot(forProjectPath path: String) -> [SubagentSummary] {
        snapshots[path] ?? []
    }

    public func isRefreshing(forProjectPath path: String) -> Bool {
        refreshing.contains(path)
    }

    public func hasSnapshot(forProjectPath path: String) -> Bool {
        snapshots[path] != nil
    }

    public func refresh(forProjectPath path: String) async {
        refreshing.insert(path)
        let dir = directory(inProject: path)
        let result = await Task.detached(priority: .userInitiated) {
            Self.readFromDisk(dir: dir, projectRoot: path)
        }.value
        snapshots[path] = result
        refreshing.remove(path)
    }

    private func scheduleRefresh(forProjectPath path: String) {
        Task { @MainActor [weak self] in
            await self?.refresh(forProjectPath: path)
        }
    }

    // MARK: - Read

    /// Full file content including frontmatter. Used by the sidebar editor.
    public func read(_ ref: SubagentRef) throws -> String {
        try String(contentsOf: ref.url, encoding: .utf8)
    }

    /// Full content by name (frontmatter + body). Throws if the file is
    /// absent.
    public func readByName(projectRoot: String, name: String) throws -> (SubagentRef, String) {
        let ref = SubagentRef(url: fileURL(projectRoot: projectRoot, name: name))
        let content = try String(contentsOf: ref.url, encoding: .utf8)
        return (ref, content)
    }

    /// Parsed body (frontmatter stripped) + parsed frontmatter. Used by
    /// `send_agent_message`: the body is what gets placeholder-substituted
    /// and delivered; the frontmatter is consulted for the canonical
    /// subagent name.
    public func readBody(projectRoot: String, name: String) throws -> (SubagentRef, body: String, frontmatter: SubagentFrontmatter) {
        let (ref, content) = try readByName(projectRoot: projectRoot, name: name)
        let (fm, body) = try SubagentFrontmatterParser.parse(content)
        return (ref, body, fm)
    }

    // MARK: - Write

    /// Plain write of full content to an existing ref. Used by the sidebar
    /// editor's autosave. Still validates — a save that would leave the
    /// file with malformed frontmatter is rejected so the on-disk state
    /// can never silently drift to invalid.
    public func write(_ ref: SubagentRef, content: String) throws {
        _ = try SubagentFrontmatterParser.validate(content)
        try content.write(to: ref.url, atomically: true, encoding: .utf8)
        objectWillChange.send()
        invalidateSnapshot(for: ref)
    }

    // MARK: - Create / update / delete

    /// Create a new subagent. Refuses if a file with the same name already
    /// exists. Validates frontmatter before writing.
    public func create(projectRoot: String, name: String, content: String) throws -> SubagentRef {
        let safe = Self.sanitizeName(name)
        let dir = directory(inProject: projectRoot)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = fileURL(projectRoot: projectRoot, name: safe)
        if FileManager.default.fileExists(atPath: url.path) {
            throw SubagentError.alreadyExists(safe)
        }
        _ = try SubagentFrontmatterParser.validate(content)
        try content.write(to: url, atomically: true, encoding: .utf8)
        objectWillChange.send()
        scheduleRefresh(forProjectPath: projectRoot)
        return SubagentRef(url: url)
    }

    public func update(projectRoot: String, name: String, content: String) throws -> SubagentRef {
        let url = fileURL(projectRoot: projectRoot, name: Self.sanitizeName(name))
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SubagentError.notFound(name)
        }
        _ = try SubagentFrontmatterParser.validate(content)
        try content.write(to: url, atomically: true, encoding: .utf8)
        objectWillChange.send()
        scheduleRefresh(forProjectPath: projectRoot)
        return SubagentRef(url: url)
    }

    public func delete(_ ref: SubagentRef) throws {
        try FileManager.default.removeItem(at: ref.url)
        objectWillChange.send()
        invalidateSnapshot(for: ref)
    }

    public func deleteByName(projectRoot: String, name: String) throws {
        let url = fileURL(projectRoot: projectRoot, name: Self.sanitizeName(name))
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
            objectWillChange.send()
            scheduleRefresh(forProjectPath: projectRoot)
        }
    }

    /// Re-derive projectRoot from a `SubagentRef` (its URL lives at
    /// `<root>/.claude/agents/<name>.md`) and kick a snapshot refresh.
    private func invalidateSnapshot(for ref: SubagentRef) {
        let path = ref.url
            .deletingLastPathComponent()  // agents/
            .deletingLastPathComponent()  // .claude/
            .deletingLastPathComponent()  // <root>
            .path
        scheduleRefresh(forProjectPath: path)
    }

    /// Overwrite an existing file with its bundled default, if we ship one
    /// by that name. Used by the "Restore default…" menu affordance so
    /// users who've drifted from the latest canned subagent can opt back
    /// in without hand-copying.
    @discardableResult
    public func restoreDefault(projectRoot: String, name: String) throws -> SubagentRef {
        let safe = Self.sanitizeName(name)
        guard let match = DefaultSubagents.all.first(where: { $0.name == safe }) else {
            throw SubagentError.noDefault(safe)
        }
        _ = try SubagentFrontmatterParser.validate(match.content)
        let dir = directory(inProject: projectRoot)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = fileURL(projectRoot: projectRoot, name: safe)
        try match.content.write(to: url, atomically: true, encoding: .utf8)
        objectWillChange.send()
        scheduleRefresh(forProjectPath: projectRoot)
        return SubagentRef(url: url)
    }

    /// Generate a unique "untitled" filename for the sidebar's "New subagent"
    /// affordance. Returns the name without `.md`.
    public func uniqueName(projectRoot: String, base: String = "untitled") -> String {
        let dir = directory(inProject: projectRoot)
        let fm = FileManager.default
        var candidate = base
        var n = 1
        while fm.fileExists(atPath: dir.appendingPathComponent("\(candidate).md").path) {
            n += 1
            candidate = "\(base)-\(n)"
        }
        return candidate
    }

    // MARK: - Helpers

    private func fileURL(projectRoot: String, name: String) -> URL {
        directory(inProject: projectRoot).appendingPathComponent("\(name).md")
    }

    /// Subagent `name` in frontmatter must match `^[a-z][a-z0-9-]*$`; we
    /// apply the same rule to filenames. Falls back to `untitled` on an
    /// empty result.
    public static func sanitizeName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces).lowercased()
        let allowed = trimmed.map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "-" { return ch }
            return "-"
        }
        let compressed = String(allowed).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        if compressed.isEmpty { return "untitled" }
        // First character must be a letter. Prepend `a-` if numeric.
        if let first = compressed.first, first.isNumber { return "a-\(compressed)" }
        return compressed
    }
}

public enum SubagentError: Error, LocalizedError {
    case alreadyExists(String)
    case notFound(String)
    case noDefault(String)
    case unresolvedPlaceholders([String])
    case subagentNotFound(name: String, projectRoot: String)

    public var errorDescription: String? {
        switch self {
        case .alreadyExists(let name): return "subagent already exists: \(name)"
        case .notFound(let name): return "subagent not found: \(name)"
        case .noDefault(let name): return "no bundled default exists for subagent: \(name)"
        case .unresolvedPlaceholders(let tokens):
            return "unresolved placeholders: \(tokens.joined(separator: ", "))"
        case .subagentNotFound(let name, let path):
            return "subagent '\(name)' not found at \(path)/.claude/agents"
        }
    }
}

// MARK: - Placeholder substitution

public enum SubagentRenderer {
    /// Matches `{{UPPER_SNAKE}}` tokens only.
    public static let placeholderRegex: NSRegularExpression = {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"\{\{([A-Z_][A-Z0-9_]*)\}\}"#)
    }()

    /// Substitutes `{{KEY}}` tokens in `body` using `values`. Returns the
    /// rendered string and a sorted list of any remaining unresolved
    /// tokens. Same semantics as the previous `TemplateRenderer` —
    /// `send_agent_message` still rejects the send if unresolved is
    /// non-empty.
    public static func render(body: String, values: [String: String]) -> (rendered: String, unresolved: [String]) {
        var out = body
        for (key, value) in values {
            out = out.replacingOccurrences(of: "{{\(key)}}", with: value)
        }
        var unresolved = Set<String>()
        let range = NSRange(out.startIndex..<out.endIndex, in: out)
        let matches = placeholderRegex.matches(in: out, range: range)
        for m in matches where m.numberOfRanges >= 2 {
            if let r = Range(m.range(at: 1), in: out) {
                unresolved.insert(String(out[r]))
            }
        }
        return (out, unresolved.sorted())
    }
}
