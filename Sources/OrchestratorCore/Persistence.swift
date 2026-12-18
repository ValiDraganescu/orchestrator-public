import Foundation
import OrchestratorShared

// MARK: - Current shape (latest version)
//
// `PersistedSession`, `PersistedRoot`, and `PersistedState` are typealiases
// for the latest versioned shape, so call sites in `Store.swift` keep
// referring to "the current shape" without caring about version numbers.
//
// To bump:
//   1. Freeze the current `PersistedSessionV<n>` / `PersistedRootV<n>` /
//      `PersistedStateV<n>` definitions (do NOT edit them again).
//   2. Add `PersistedSessionV<n+1>` etc. with the new fields/renames.
//   3. Add `migrateV<n>toV<n+1>(_ old: PersistedStateV<n>) -> PersistedStateV<n+1>`.
//   4. Bump `currentSchemaVersion` and update the typealiases below.
//   5. Add the case to `migrate(...)` so on-disk files can be carried forward.
//
// Old snapshot structs stay in the binary forever — the cost of carrying
// them is a few bytes of compiled code in exchange for never losing a user's
// data again on a schema change.

public typealias PersistedSession = PersistedSessionV5
public typealias PersistedRoot = PersistedRootV5
public typealias PersistedState = PersistedStateV5

// MARK: - V4 — frozen snapshot
//
// First versioned snapshot kept in code. Pre-V4 (no `schemaVersion` key, or
// `schemaVersion < 4`) is unrecoverable from this build — no V3 struct is
// preserved here because we've never had to migrate from it before, and the
// pre-V4 wipe-and-rotate behaviour was the prior contract.

public struct PersistedSessionV4: Codable {
    public var id: UUID
    public var customTitle: String?
    public var cwd: String?
    public var children: [PersistedSessionV4]
    public var isClaudeTerminal: Bool?
    public var claudeSessionID: String?
    public var narrationMode: String?
}

public struct PersistedRootV4: Codable {
    public var id: UUID
    public var customTitle: String?
    public var cwd: String
    public var children: [PersistedSessionV4]
}

public struct PersistedStateV4: Codable {
    public var schemaVersion: Int?
    public var selectedID: UUID?
    public var roots: [PersistedRootV4]
}

// MARK: - V5 — current
//
// Adds `worktreePath` + `worktreeBranch` on `PersistedSessionV5` for the
// "New Worktree Claude Code Terminal Here" feature.

public struct PersistedSessionV5: Codable {
    public var id: UUID
    public var customTitle: String?
    public var cwd: String?
    public var children: [PersistedSessionV5]
    public var isClaudeTerminal: Bool?
    public var claudeSessionID: String?
    public var narrationMode: String?
    public var worktreePath: String?
    public var worktreeBranch: String?
    /// Branch the worktree was forked from. The cleanup sheet always merges
    /// back into this branch (no longer user-pickable). Optional + Codable
    /// default-decodes nil for sessions persisted before this field existed,
    /// so no schema bump is needed.
    public var worktreeForkedFrom: String?
    /// `SessionKind` raw value (`"shell"` / `"claude"` / `"run"`). Additive
    /// optional — sessions persisted before this field existed decode `nil`
    /// and the rehydrate path falls back to the legacy `isClaudeTerminal`
    /// flag. No schema bump per `CLAUDE.md` → "Schema versioning + migration
    /// discipline". `.run` sessions are not persisted (killed on quit), so
    /// in practice only `.shell` / `.claude` ever land here.
    ///
    /// Save-side decision: write `kind` going forward AND keep writing
    /// `isClaudeTerminal` (for `.claude` only) so an older Orchestrator build
    /// rolled back over this state.json can still rehydrate Team correctly.
    /// The two fields are kept in sync at save time.
    public var kind: String?
    /// Claude Code subagent identity for this terminal — the name of the
    /// `<projectRoot>/.claude/agents/<name>.md` file passed as `--agent <name>`
    /// on every claude launch. Nil → plain Claude session (no `--agent` flag).
    /// Additive optional, decodes nil on older state.json. No schema bump.
    ///
    /// Only meaningful on `.claude` kind sessions. Persisted so an architect
    /// terminal spawned by /orc-pm survives an Orchestrator restart with full
    /// identity (frontmatter `tools:` whitelist, `model:`, etc. re-applied on
    /// relaunch).
    public var agent: String?
    /// Optional Claude model override for this terminal — passed as
    /// `claude --model <id>` on every launch. Nil → no `--model` flag (Claude
    /// Code's own default). Additive optional, decodes nil on older
    /// state.json. No schema bump per CLAUDE.md → "Schema versioning +
    /// migration discipline" (same additive path as `agent`). Only meaningful
    /// on `.claude` kind sessions.
    public var model: String?
    /// Optional Claude effort override (`claude --effort`). Additive optional.
    public var effort: String?
    /// `AgentEngine` raw value of a `.claude`-kind (agent) terminal. Additive
    /// optional: nil = `.claude`, so only Grok agents write it.
    public var engine: String?
    /// `EnvSetChoice.persisted` this terminal runs with (`"none"` or an
    /// env set id), stamped at its first spawn. Additive optional: nil =
    /// not spawned yet, so the project's active set is stamped then.
    public var envSet: String?
    /// The agent's "Up next" prompts (`PromptQueueDispatcher`). Additive
    /// optional: nil = empty.
    public var promptQueue: [QueuedPrompt]?
    /// The queue is paused. Additive optional: nil = not paused.
    public var promptQueuePaused: Bool?
    /// The agent's tracked issues (`TrackedIssues/`). Additive optional:
    /// nil = none.
    public var trackedIssues: [TrackedIssue]?
    /// The highest tracked issue number ever given in this terminal.
    /// Additive optional: nil = the highest number in `trackedIssues`.
    public var trackedIssueHighWater: Int?
    /// A Claude agent's launch options (`ClaudeLaunchOptions`: Code Mode,
    /// channels, permission mode, Chrome). Additive optional: nil = the
    /// standard ones, which every agent had before.
    public var launchOptions: ClaudeLaunchOptions?
    /// The homework check's choice (`HomeworkCheckOverride` raw value). Additive optional:
    /// nil = automatic; an unknown value reads as automatic.
    public var homeworkCheck: String?
}

public struct PersistedRootV5: Codable {
    public var id: UUID
    public var customTitle: String?
    public var cwd: String
    public var children: [PersistedSessionV5]
    /// Orchestrator-scoped default branch for **Worktree dispatch**
    /// (PRD_18). Additive optional — older `state.json` files written
    /// before this field existed decode `nil` without a schema bump per
    /// CLAUDE.md → "Schema versioning + migration discipline".
    public var defaultBranch: String?
    /// Number of times the user has selected this project from the
    /// sidebar — the input to the **By Usage** sort mode (PRD_28).
    /// Additive optional — older `state.json` files written before this
    /// field existed decode `nil`, which the rehydrate path reads as `0`.
    /// No schema bump per CLAUDE.md → "Schema versioning + migration
    /// discipline" (same additive path used for `defaultBranch`).
    public var usageCount: Int?
    /// Wall-clock time of the most recent selection of this project.
    /// Additive optional — older files decode `nil`. Surfaced on
    /// `RootProject` so the **By Usage** sort can break ties / decay by
    /// recency in later PRD_28 slices. No schema bump.
    public var lastSelectedAt: Date?
    /// Claude profile (`ClaudeProfile.id`) every Claude launched for this
    /// project runs under — a separate `CLAUDE_CONFIG_DIR` / account.
    /// Additive optional; `nil` = the master `~/.claude`. No schema bump.
    public var claudeProfileID: UUID?
    /// `GrokProfileChoice.persisted`: nil = follow the Claude profile,
    /// "master" = `~/.grok`, else a `GrokProfile.id`. Additive optional.
    public var grokProfile: String?
    /// Team-sidebar worktree tints (normalized worktree path → color raw
    /// value). Additive optional; `nil` = none assigned yet. No schema bump.
    public var worktreeColors: [String: String]?
    /// Where the user was in this project (`ProjectNavigation`). Additive
    /// optional; its decoder never throws. No schema bump.
    public var navigation: ProjectNavigation?
    /// Order of the linked worktrees' tabs (normalized paths), set by
    /// dragging a tab. Additive optional; nil = git's order. No schema bump.
    public var worktreeOrder: [String]?
    /// Order of the Lab's session tabs (session UUIDs, `run:<config>`), set
    /// by dragging a tab. Additive optional; nil = agents, terminals, runs.
    public var sessionTabOrder: [String]?
    /// Plain terminals (session UUIDs) and runs (`run:<config>`) shown as
    /// tabs beside the agents. Additive optional; nil = none. No schema bump.
    public var favoriteTabs: [String]?
    /// Which checkout's agent made each linked worktree (normalized
    /// worktree path → normalized checkout path). Additive optional; nil =
    /// none recorded. No schema bump.
    public var worktreeOwners: [String: String]?
    /// The project's env sets (id + name; the variables are in the
    /// Keychain, `EnvSetVault`). Additive optional; nil = none.
    public var envSets: [EnvSet]?
    /// The env set new terminals of this project start with. Additive
    /// optional; nil = none.
    public var activeEnvSetID: UUID?
    /// `WorkerIntegration.persisted`: what a manager agent does with an
    /// accepted worker branch. Additive optional; nil = handoff.
    public var workerIntegration: String?

    public init(
        id: UUID,
        customTitle: String? = nil,
        cwd: String,
        children: [PersistedSessionV5] = [],
        defaultBranch: String? = nil,
        usageCount: Int? = nil,
        lastSelectedAt: Date? = nil,
        claudeProfileID: UUID? = nil,
        worktreeColors: [String: String]? = nil,
        navigation: ProjectNavigation? = nil,
        grokProfile: String? = nil,
        worktreeOrder: [String]? = nil,
        envSets: [EnvSet]? = nil,
        activeEnvSetID: UUID? = nil,
        sessionTabOrder: [String]? = nil,
        worktreeOwners: [String: String]? = nil,
        favoriteTabs: [String]? = nil,
        workerIntegration: String? = nil
    ) {
        self.id = id
        self.workerIntegration = workerIntegration
        self.worktreeOwners = worktreeOwners
        self.favoriteTabs = favoriteTabs
        self.sessionTabOrder = sessionTabOrder
        self.envSets = envSets
        self.activeEnvSetID = activeEnvSetID
        self.customTitle = customTitle
        self.cwd = cwd
        self.children = children
        self.defaultBranch = defaultBranch
        self.usageCount = usageCount
        self.lastSelectedAt = lastSelectedAt
        self.claudeProfileID = claudeProfileID
        self.worktreeColors = worktreeColors
        self.navigation = navigation
        self.grokProfile = grokProfile
        self.worktreeOrder = worktreeOrder
    }
}

public struct PersistedStateV5: Codable {
    /// Explicit init with defaults for every additive optional so that
    /// existing call sites (`migrateV4toV5`, `Store.save`) keep working
    /// when new optionals are added without forcing every caller to pass
    /// `nil` for fields it doesn't care about.
    public init(
        schemaVersion: Int? = nil,
        selectedID: UUID? = nil,
        roots: [PersistedRootV5] = [],
        currentTab: String? = nil,
        prdSequences: [String: PRDSequenceStateV1]? = nil,
        prdOrderOverride: [String: [String: [String]]]? = nil,
        taskOrderOverride: [String: [String: [String: [String]]]]? = nil,
        projectSortMode: String? = nil,
        projectManualOrder: [UUID]? = nil,
        assistantRoot: PersistedRootV5? = nil,
        selectedProjectID: UUID? = nil,
        starredProjects: [UUID]? = nil,
        videoRoot: PersistedRootV5? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.selectedID = selectedID
        self.roots = roots
        self.currentTab = currentTab
        self.prdSequences = prdSequences
        self.prdOrderOverride = prdOrderOverride
        self.taskOrderOverride = taskOrderOverride
        self.projectSortMode = projectSortMode
        self.projectManualOrder = projectManualOrder
        self.assistantRoot = assistantRoot
        self.selectedProjectID = selectedProjectID
        self.starredProjects = starredProjects
        self.videoRoot = videoRoot
    }

    public var schemaVersion: Int?
    public var selectedID: UUID?
    public var roots: [PersistedRootV5]
    /// Top-level "app" the user last had focused (Projects / Passwords /
    /// future siblings). Stored as a raw string rather than the `AppTab`
    /// enum so adding/removing tab cases is decode-safe — unknown values
    /// fall back to `.projects` at the call site.
    ///
    /// Optional + nil-default keeps this additive — older `state.json`
    /// files written before this field existed decode without a schema
    /// bump (no V6 needed).
    public var currentTab: String?
    /// Per-project monotonic counters for PRDs and tasks. The knowledge
    /// (PRD/task content) lives on the file system at
    /// `<projectRoot>/.orchestrator/prds/<stage>/PRD_<n>-<slug>.md` and
    /// `.../tasks/<prd-filename-no-ext>/<stage>/TASK_<m>-<slug>.md`;
    /// only the numeric sequence is persisted here so allocations are
    /// stable across stage transitions and survive deletions.
    ///
    /// Keyed by absolute project root path. Optional + nil-default keeps
    /// this additive — no schema bump.
    public var prdSequences: [String: PRDSequenceStateV1]?
    /// Per-stage ordering override for PRDs in the V2 kanban Library zone.
    /// Shape: `projectRoot → stage → [filename]`, where `stage` is one of
    /// `triage` / `todo` / `in-progress` / `qa` / `done` and each filename
    /// is the PRD's basename (`PRD_<n>-<slug>.md`).
    ///
    /// Filename renames are off the table (PRD numbers must stay stable),
    /// so reorder-within-a-column is expressed as an ordering vector here
    /// instead. Render rules: consult the override first; PRDs whose
    /// filename is absent from the override append at the end in
    /// filename-sort order; entries in the override whose file is no
    /// longer in the named stage are skipped (covers external `mv`s).
    ///
    /// Optional + nil-default keeps this additive — no schema bump per
    /// `CLAUDE.md` → "Schema versioning + migration discipline".
    public var prdOrderOverride: [String: [String: [String]]]?
    /// Per-task per-PRD per-stage ordering override consumed by the V2
    /// kanban's bottom task board (PRD_15 / TASK_6). Shape:
    /// `projectRoot → prdKey → task-stage rawValue → [filename]`. The
    /// extra level of nesting (prdKey) vs `prdOrderOverride` reflects
    /// the fact that tasks are per-PRD scoped — cross-PRD task moves
    /// are deliberately not supported.
    ///
    /// Render rules and self-healing semantics mirror
    /// `prdOrderOverride`: override entries place first; not-in-
    /// override files append in filename-ascending order; entries
    /// pointing at files no longer in the named stage are silently
    /// skipped on render and pruned on next drop.
    ///
    /// Optional + nil-default keeps this additive — no schema bump.
    public var taskOrderOverride: [String: [String: [String: [String]]]]?
    /// `ProjectSortMode` raw value (`"usage"` / `"dateAdded"` / `"manual"`)
    /// driving the **Projects sidebar** ordering (PRD_28). Stored as a raw
    /// string rather than the enum so adding/removing cases is decode-safe
    /// — an unknown value falls back to `.usage` at the call site.
    ///
    /// Optional + nil-default keeps this additive — older `state.json`
    /// files written before this field existed decode `nil` and the
    /// rehydrate path keeps the default `.usage`. No schema bump per
    /// CLAUDE.md → "Schema versioning + migration discipline".
    public var projectSortMode: String?
    /// User-defined project ordering for the **Manual** sort mode
    /// (PRD_28). A vector of `RootProject` UUIDs; the manual-sort
    /// projection places roots in this order, appending any root absent
    /// from the vector at the end in `roots` insertion order. Filled by a
    /// later PRD_28 slice — `nil` until the user reorders.
    ///
    /// Optional + nil-default keeps this additive — no schema bump.
    public var projectManualOrder: [UUID]?
    /// The personal assistant's dedicated session tree — the ⌘4 Assistant
    /// tab's root (cwd = `AssistantHome.path()`) with its single Claude
    /// child. Kept OUT of `roots` on purpose: the assistant is not a
    /// project and must not appear in the Projects sidebar or any
    /// roots-derived projection. Reuses `PersistedRootV5` so the session
    /// subtree round-trips through the existing serialize/rehydrate code.
    ///
    /// Optional + nil-default keeps this additive — older `state.json`
    /// files decode `nil` (assistant not yet visited). No schema bump per
    /// CLAUDE.md → "Schema versioning + migration discipline".
    public var assistantRoot: PersistedRootV5?
    /// The project the Projects tab last showed. Additive optional — older
    /// files decode `nil` and the first project is shown. No schema bump.
    public var selectedProjectID: UUID?
    /// Starred projects, shown as one-click chips in the window toolbar,
    /// in strip order. Additive optional — older files decode `nil`.
    public var starredProjects: [UUID]?
    /// The Video tab's agents (cwd = `VideoHome.path`), kept out of `roots`
    /// like `assistantRoot`. Additive optional: older files decode `nil`.
    public var videoRoot: PersistedRootV5?
}

/// Counters owned by `TerminalStore` and persisted alongside the rest of
/// the app state. `V1` suffix is precautionary in case the shape changes
/// later — current shape: a project-wide PRD counter plus a per-PRD task
/// counter map keyed by PRD filename without `.md`.
public struct PRDSequenceStateV1: Codable {
    public var nextPRD: Int
    public var nextTaskByPrd: [String: Int]

    public init(nextPRD: Int = 1, nextTaskByPrd: [String: Int] = [:]) {
        self.nextPRD = nextPRD
        self.nextTaskByPrd = nextTaskByPrd
    }
}

// MARK: - Migration chain

private func migrateV4toV5(_ old: PersistedStateV4) -> PersistedStateV5 {
    func migrateSession(_ s: PersistedSessionV4) -> PersistedSessionV5 {
        PersistedSessionV5(
            id: s.id,
            customTitle: s.customTitle,
            cwd: s.cwd,
            children: s.children.map(migrateSession),
            isClaudeTerminal: s.isClaudeTerminal,
            claudeSessionID: s.claudeSessionID,
            narrationMode: s.narrationMode,
            worktreePath: nil,
            worktreeBranch: nil
        )
    }
    func migrateRoot(_ r: PersistedRootV4) -> PersistedRootV5 {
        PersistedRootV5(
            id: r.id,
            customTitle: r.customTitle,
            cwd: r.cwd,
            children: r.children.map(migrateSession)
        )
    }
    return PersistedStateV5(
        schemaVersion: 5,
        selectedID: old.selectedID,
        roots: old.roots.map(migrateRoot)
    )
}

// MARK: - Loader

/// Outcome of `Persistence.load()`. Keeps the call site simple while still
/// letting the caller surface a one-shot dialog when the file couldn't be
/// loaded — silent ghosting is the bug we're fixing.
public enum LoadOutcome {
    /// File didn't exist — first launch, nothing to migrate.
    case empty
    /// Decoded straight into the current shape, no migration needed.
    case loaded(PersistedState)
    /// Decoded into an older shape and migrated forward. Caller should
    /// persist the new shape on next save (writer always emits current).
    case migrated(state: PersistedState, fromVersion: Int)
    /// Couldn't decode the file — a timestamped backup was written and the
    /// app should start empty. Show the user a dialog with the backup path.
    case failed(reason: String, backupPath: String?)
    /// File schemaVersion is newer than this build can handle. Backed up;
    /// caller should prompt the user (likely to update or restore an older
    /// build).
    case fromFuture(version: Int, backupPath: String?)
}

public enum Persistence {
    /// Bumped to 5 for per-session worktreePath/worktreeBranch. Older files
    /// are migrated forward via the `migrateV<n>toV<n+1>` chain — no data
    /// loss. The file on disk is rewritten to the latest version on next
    /// save.
    public static let currentSchemaVersion = 5

    /// Optional top-level fields of `state.json` that earlier builds wrote
    /// and this one ignores (the decoder skips unknown keys, so no schema
    /// bump). `load` backs the file up once before a save drops them.
    static let retiredTopLevelKeys = ["krakenRoot"]

    /// `~/Library/Application Support/<AppName>/state.json` where
    /// `<AppName>` is `AppSupportNamespace.name` — `Orchestrator` for the
    /// live app, `OrchestratorTest` for the sibling test bundle.
    public static var fileURL: URL {
        let fm = FileManager.default
        let base = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = (base ?? fm.homeDirectoryForCurrentUser)
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }

    /// Directory holding `state.json` and any `state.json.backup-*.json`
    /// snapshots. Exposed so the "Restore from Backup…" menu can list the
    /// files.
    public static var stateDirectory: URL {
        fileURL.deletingLastPathComponent()
    }

    /// All timestamped backups, newest first. Filename format:
    ///   `state.json.backup-<ISO8601-no-colons>-<reason>.json`
    public static func listBackups() -> [URL] {
        let fm = FileManager.default
        let dir = stateDirectory
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let backups = items.filter {
            $0.lastPathComponent.hasPrefix("state.json.backup-")
                && $0.lastPathComponent.hasSuffix(".json")
        }
        return backups.sorted { lhs, rhs in
            let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return l > r
        }
    }

    /// Copy `state.json` to `state.json.backup-<timestamp>-<reason>.json`.
    /// Never overwrites — the timestamp is the unique key. Returns the
    /// destination path on success, nil if there's nothing to back up or the
    /// copy failed.
    @discardableResult
    public static func backup(reason: String) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return nil }
        let stamp = isoStamp()
        let safeReason = reason
            .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
        let dst = fileURL
            .deletingLastPathComponent()
            .appendingPathComponent("state.json.backup-\(stamp)-\(safeReason).json")
        do {
            // Defensive: if a backup with the same name somehow exists
            // (clock skew, user fiddling), append a UUID suffix rather than
            // overwriting it. Never overwrite a backup file.
            let target: URL = {
                if !fm.fileExists(atPath: dst.path) { return dst }
                let suffix = String(UUID().uuidString.prefix(6))
                return dst.deletingPathExtension()
                    .appendingPathExtension("\(suffix).json")
            }()
            try fm.copyItem(at: fileURL, to: target)
            Log.info("Persistence.backup: \(target.path) (reason: \(reason))")
            return target.path
        } catch {
            Log.info("Persistence.backup failed for \(dst.path): \(error)")
            return nil
        }
    }

    private static func isoStamp() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate, .withTime]
        // ISO8601 includes ":" in the time portion which is awkward in
        // filenames on some tooling. Strip them.
        return f.string(from: Date()).replacingOccurrences(of: ":", with: "")
    }

    /// Load + migrate. Always returns a `LoadOutcome` rather than a raw
    /// `PersistedState?` so the caller can present an appropriate dialog
    /// on `.failed` / `.fromFuture` rather than silently starting empty.
    public static func load() -> LoadOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return .empty }
        guard let data = try? Data(contentsOf: fileURL) else {
            let backup = backup(reason: "unreadable")
            return .failed(reason: "Could not read state.json", backupPath: backup)
        }

        // Peek at the schemaVersion before committing to a struct shape.
        // A nil/missing version means "older than the first frozen snapshot
        // (V4)" — we have no migration for that.
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let version = object?["schemaVersion"] as? Int

        // A field this build no longer reads is dropped by the next save.
        // Keep the file as it was first: backups are the recovery path.
        if let object, retiredTopLevelKeys.contains(where: { object[$0] != nil && !(object[$0] is NSNull) }) {
            _ = backup(reason: "retired-fields")
        }

        guard let v = version else {
            let backup = backup(reason: "no-schema-version")
            return .failed(
                reason: "state.json has no schemaVersion field — file may be corrupted or from a build older than v4.",
                backupPath: backup
            )
        }

        if v > currentSchemaVersion {
            let backup = backup(reason: "from-future-v\(v)")
            return .fromFuture(version: v, backupPath: backup)
        }

        // Decode-then-migrate. Each branch decodes into the matching
        // versioned shape and chains migrations up to current. Any decode
        // failure here means "the JSON is shaped differently than what V<v>
        // expects" — surface as failure with backup, don't silently drop.
        do {
            let decoder = JSONDecoder()
            switch v {
            case 4:
                let v4 = try decoder.decode(PersistedStateV4.self, from: data)
                let v5 = migrateV4toV5(v4)
                return .migrated(state: v5, fromVersion: 4)
            case 5:
                let v5 = try decoder.decode(PersistedStateV5.self, from: data)
                return .loaded(v5)
            default:
                // Future-proofing: if we ever add V6 etc. and forget the
                // case here, this catches it loudly instead of silently
                // wiping. The compiler can't enforce exhaustiveness on Int
                // so we own this defensively.
                let backup = backup(reason: "unhandled-version-v\(v)")
                return .failed(
                    reason: "Unhandled schemaVersion \(v) — this build doesn't know how to migrate it.",
                    backupPath: backup
                )
            }
        } catch {
            let backup = backup(reason: "decode-failed-v\(v)")
            return .failed(
                reason: "state.json (schemaVersion \(v)) failed to decode: \(error.localizedDescription)",
                backupPath: backup
            )
        }
    }

    public static func save(_ state: PersistedState) {
        var stamped = state
        stamped.schemaVersion = currentSchemaVersion
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(stamped)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Log.info("Persistence.save failed: \(error)")
        }
    }

    /// Atomically swap `state.json` with the contents of `backupURL`. The
    /// current `state.json` (if any) is itself backed up before the swap so
    /// the restore is reversible. Returns the path of the pre-swap backup
    /// for the caller to mention in its confirmation, or nil when there was
    /// no prior `state.json` (fresh install).
    @discardableResult
    public static func restore(from backupURL: URL) throws -> String? {
        let fm = FileManager.default
        // Snapshot the current state.json so the user can undo this restore.
        let preRestoreBackup = backup(reason: "pre-restore")
        if fm.fileExists(atPath: fileURL.path) {
            try fm.removeItem(at: fileURL)
        }
        try fm.copyItem(at: backupURL, to: fileURL)
        Log.info("Persistence.restore: copied \(backupURL.path) → state.json (pre-restore backup: \(preRestoreBackup ?? "none"))")
        return preRestoreBackup
    }
}
