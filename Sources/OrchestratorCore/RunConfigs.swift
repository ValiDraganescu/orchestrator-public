import Foundation

/// A named, project-scoped runnable command. Stored as
/// `<projectRoot>/.orchestrator/runs/<name>.json` — committed to the repo so
/// a teammate cloning the project picks up the same configs. `cwd` null
/// means "the project root". The environment is the project env set named
/// by `envSet` (null = the project's active set, `"none"` = no set), then
/// the config's own ad hoc `env` on top, overriding a set variable of the
/// same name. Only the set's name is stored here, never a value: the file
/// is committed.
public struct RunConfig: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var command: String
    public var cwd: String?
    /// Ad hoc variables, applied over the env set's.
    public var env: [String: String]?
    /// Name of the project env set this run starts with; nil = the
    /// project's active set, `RunConfig.noEnvSet` = none.
    public var envSet: String?
    /// Ports the user declares this run will bind. Merged with the lsof-
    /// detected port set so the UI can show subdomain links from the moment
    /// of spawn (before the process has had time to listen). Nil → rely
    /// entirely on lsof detection.
    public var ports: [Int]?

    public init(id: UUID = UUID(), name: String, command: String, cwd: String? = nil, env: [String: String]? = nil, envSet: String? = nil, ports: [Int]? = nil) {
        self.id = id
        self.name = name
        self.command = command
        self.cwd = cwd
        self.env = env
        self.envSet = envSet
        self.ports = ports
    }

    /// `envSet` value meaning "no env set, ad hoc variables only".
    public static let noEnvSet = "none"
}

/// Snapshot entry pairing a `RunConfigRef` with its parsed body. Sendable
/// so the async snapshot refresh can hand it across an actor boundary.
public struct RunConfigEntry: Identifiable, Hashable, Sendable {
    public let ref: RunConfigRef
    public let config: RunConfig
    public var id: URL { ref.id }
    public init(ref: RunConfigRef, config: RunConfig) {
        self.ref = ref
        self.config = config
    }
}

/// Lightweight reference to a run config on disk. Mirrors `SubagentRef` /
/// `SlashCommandRef` so the sidebar selection type and detail-pane wiring
/// (Phase B) can carry the same shape.
public struct RunConfigRef: Identifiable, Hashable, Codable, Sendable {
    public let url: URL
    public var id: URL { url }

    /// Filename stem (without `.json`). Matches the config's `name` when
    /// the file was written via `RunConfigStore`.
    public var name: String {
        url.deletingPathExtension().lastPathComponent
    }

    public var filename: String { url.lastPathComponent }
}

@MainActor
public final class RunConfigStore: ObservableObject {
    public init() {}

    // MARK: - Paths

    /// `<projectRoot>/.orchestrator/runs/`
    public func directory(inProject projectRoot: String) -> URL {
        URL(fileURLWithPath: projectRoot, isDirectory: true)
            .appendingPathComponent(".orchestrator", isDirectory: true)
            .appendingPathComponent("runs", isDirectory: true)
    }

    // MARK: - Filesystem watching (same pattern as SlashCommandsStore)
    //
    // External writes (`create_run` MCP tool from another process, git
    // checkout, hand edits) won't fire `objectWillChange` here, so a
    // directory-level kqueue watch closes the gap. One watch per open
    // `RootProject`, started from `TerminalStore.onRootAdded` (Phase C
    // wiring) and torn down on `onRootRemoved`.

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

    /// List run configs in this project, sorted by name. Pure: no
    /// `@Published` mutation, no subprocess. Safe to call from a SwiftUI
    /// `body` per CLAUDE.md → "Render-cycle safety".
    public func list(inProject projectRoot: String) -> [RunConfig] {
        Self.readRefsFromDisk(dir: directory(inProject: projectRoot)).map { $0.config }
    }

    /// Variant returning refs alongside the parsed config. Sidebar rows
    /// hold a ref so they can drive `SidebarSelection.runConfig` without
    /// re-resolving the URL on click.
    public func listRefs(inProject projectRoot: String) -> [(ref: RunConfigRef, config: RunConfig)] {
        Self.readRefsFromDisk(dir: directory(inProject: projectRoot)).map { ($0.ref, $0.config) }
    }

    /// Hot path hoisted into a `nonisolated` static so async snapshot
    /// refresh can run it off the main actor. Returns a Sendable shape
    /// (`RunConfigEntry`) instead of a tuple so it can cross the actor
    /// boundary via `Task.detached`.
    nonisolated private static func readRefsFromDisk(dir: URL) -> [RunConfigEntry] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        var out: [RunConfigEntry] = []
        for item in items where item.pathExtension == "json" {
            if let data = try? Data(contentsOf: item),
               let cfg = try? JSONDecoder().decode(RunConfig.self, from: data) {
                out.append(RunConfigEntry(ref: RunConfigRef(url: item), config: cfg))
            }
        }
        out.sort { $0.config.name.localizedCaseInsensitiveCompare($1.config.name) == .orderedAscending }
        return out
    }

    // MARK: - Snapshots (async cache, body-safe — see PRDStore for rationale)

    @Published public private(set) var snapshots: [String: [RunConfigEntry]] = [:]
    @Published public private(set) var refreshing: Set<String> = []

    public func snapshot(forProjectPath path: String) -> [RunConfigEntry] {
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
            Self.readRefsFromDisk(dir: dir)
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

    public func read(projectRoot: String, name: String) throws -> RunConfig {
        let url = fileURL(projectRoot: projectRoot, name: name)
        return try decode(url: url)
    }

    public func readByID(projectRoot: String, id: UUID) throws -> RunConfig {
        for cfg in list(inProject: projectRoot) where cfg.id == id {
            return cfg
        }
        throw RunConfigError.notFound(id.uuidString)
    }

    // MARK: - Write

    /// Atomic write-then-rename. Validates the name before writing; throws
    /// `invalidName` for any name that doesn't match `[A-Za-z0-9_.-]+`. Does
    /// NOT check for filename collisions — `create` is the gated path for
    /// that, `write`/`update` overwrite. `objectWillChange.send()` fires so
    /// the sidebar refreshes even when the watcher hasn't yet delivered the
    /// kqueue event (e.g. same-process writes that complete before the next
    /// runloop tick).
    public func write(projectRoot: String, config: RunConfig) throws -> RunConfigRef {
        try Self.validateName(config.name)
        let dir = directory(inProject: projectRoot)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = fileURL(projectRoot: projectRoot, name: config.name)
        try encode(config, to: url)
        objectWillChange.send()
        scheduleRefresh(forProjectPath: projectRoot)
        return RunConfigRef(url: url)
    }

    /// Create a new config. Throws `alreadyExists` if a config with the
    /// same name is already on disk — callers must collision-check up front
    /// (the `package.json` import path surfaces a conflict warning per
    /// US-001 acceptance criteria).
    public func create(projectRoot: String, config: RunConfig) throws -> RunConfigRef {
        try Self.validateName(config.name)
        let dir = directory(inProject: projectRoot)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = fileURL(projectRoot: projectRoot, name: config.name)
        if FileManager.default.fileExists(atPath: url.path) {
            throw RunConfigError.alreadyExists(config.name)
        }
        try encode(config, to: url)
        objectWillChange.send()
        scheduleRefresh(forProjectPath: projectRoot)
        return RunConfigRef(url: url)
    }

    /// Patch an existing config in place (filename derived from
    /// `config.name`). Throws `notFound` if the file doesn't exist — use
    /// `rename` to change the filename portion.
    public func update(projectRoot: String, config: RunConfig) throws -> RunConfigRef {
        try Self.validateName(config.name)
        let url = fileURL(projectRoot: projectRoot, name: config.name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RunConfigError.notFound(config.name)
        }
        try encode(config, to: url)
        objectWillChange.send()
        scheduleRefresh(forProjectPath: projectRoot)
        return RunConfigRef(url: url)
    }

    // MARK: - Delete

    public func delete(projectRoot: String, name: String) throws {
        let url = fileURL(projectRoot: projectRoot, name: name)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
            objectWillChange.send()
            scheduleRefresh(forProjectPath: projectRoot)
        }
    }

    // MARK: - Rename

    /// Move the on-disk file from `<oldName>.json` to `<newName>.json` and
    /// rewrite its body with `name = newName` so the in-file field stays
    /// aligned with the filename. The new name is validated; collisions
    /// throw `alreadyExists`.
    @discardableResult
    public func rename(projectRoot: String, oldName: String, newName: String) throws -> RunConfigRef {
        try Self.validateName(newName)
        if oldName == newName {
            return RunConfigRef(url: fileURL(projectRoot: projectRoot, name: oldName))
        }
        let src = fileURL(projectRoot: projectRoot, name: oldName)
        let dst = fileURL(projectRoot: projectRoot, name: newName)
        guard FileManager.default.fileExists(atPath: src.path) else {
            throw RunConfigError.notFound(oldName)
        }
        if FileManager.default.fileExists(atPath: dst.path) {
            throw RunConfigError.alreadyExists(newName)
        }
        var cfg = try decode(url: src)
        cfg.name = newName
        // Encode to the destination first; only remove the source after a
        // successful write so a failure mid-rename leaves the old file
        // intact rather than orphaning the config.
        try encode(cfg, to: dst)
        try FileManager.default.removeItem(at: src)
        objectWillChange.send()
        scheduleRefresh(forProjectPath: projectRoot)
        return RunConfigRef(url: dst)
    }

    // MARK: - Helpers

    /// Validation rule per PRD US-007: name must match `[A-Za-z0-9_.-]+`
    /// (single-line, no path separators or whitespace). Empty rejects as
    /// `.invalidName`.
    public static func validateName(_ name: String) throws {
        guard !name.isEmpty else { throw RunConfigError.invalidName(name) }
        // Character-by-character check rather than NSRegularExpression — the
        // rule is simple and this is the hot path on every write.
        for ch in name {
            let ok = ch.isLetter || ch.isNumber || ch == "_" || ch == "." || ch == "-"
            if !ok { throw RunConfigError.invalidName(name) }
        }
    }

    private func fileURL(projectRoot: String, name: String) -> URL {
        directory(inProject: projectRoot).appendingPathComponent("\(name).json")
    }

    private func decode(url: URL) throws -> RunConfig {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(RunConfig.self, from: data)
    }

    /// Atomic write-then-rename. `JSONEncoder.outputFormatting` is set to
    /// `prettyPrinted + sortedKeys` so the on-disk file diffs cleanly under
    /// git — these are committed files and the user reviews them in PRs.
    private func encode(_ config: RunConfig, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(config)
        try data.write(to: url, options: .atomic)
    }
}

public enum RunConfigError: Error, LocalizedError {
    case alreadyExists(String)
    case notFound(String)
    case invalidName(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyExists(let name): return "run config already exists: \(name)"
        case .notFound(let name): return "run config not found: \(name)"
        case .invalidName(let name):
            return "invalid run-config name '\(name)' (allowed: letters, digits, '.', '_', '-')"
        }
    }
}
