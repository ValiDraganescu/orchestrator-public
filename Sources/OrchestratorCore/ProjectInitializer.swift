import Foundation

/// Creates the on-disk scaffolding a project needs to participate in the
/// Orchestrator storage model:
/// - `.orchestrator/runs/` for per-project run-configuration JSON files.
/// - `.claude/agents/*.md` for subagent definitions (dual-use: Claude Code's
///   `/agents` command + the PM's `send_agent_message` dispatch path).
/// - `.claude/skills/<name>/SKILL.md` (plus any sibling files the skill
///   bundles) for the seeded `/orc-*` workflow skills.
///
/// **Note on PRDs and tasks:** post-PRD_34 / ADR_0008, PRDs and tasks live
/// in an app-global SQLite-backed kanban store, NOT in `.orchestrator/prds/`
/// or `.orchestrator/tasks/`. ProjectInitializer no longer creates those
/// directories — `KanbanImporter` is the one-shot migration path for
/// legacy projects that still have those folders on disk; it quarantines
/// any legacy content into `.orchestrator/legacy/<ISO8601>/`.
///
/// Idempotent and additive by default. Never overwrites a user's edits to an
/// existing subagent or skill file (an unedited older shipped version of a
/// skill file is brought up to date, `DefaultSkillsSync`) unless `overwriteDefaults: true` is
/// passed — that mode is reserved for the "Force Re-initialize Project"
/// menu action, which restores every bundled default to its shipped
/// version. User-authored files (anything NOT in `DefaultSubagents.all` /
/// `DefaultSkills.all`) are always preserved.
///
/// **Note:** earlier versions wrote slash commands into `.claude/commands/`.
/// Claude Code merged commands and skills, so we now ship as skills only.
/// Existing `.claude/commands/*.md` files in a project are NOT cleaned up
/// here — they remain functional (Claude Code still reads the legacy path),
/// and the user can delete them when convenient. Re-init just stops writing
/// new ones into `commands/` and writes into `skills/<name>/` instead.
public enum ProjectInitializer {
    /// File paths that a force-init pass would overwrite on this project.
    /// Used by the menu action to show a confirmation dialog before
    /// actually running the destructive init.
    @MainActor
    public static func filesThatForceInitWouldOverwrite(projectRoot: String) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        let agentsDir = (projectRoot as NSString).appendingPathComponent(".claude/agents")
        for (name, _) in DefaultSubagents.all {
            let f = (agentsDir as NSString).appendingPathComponent("\(name).md")
            if fm.fileExists(atPath: f) { out.append(f) }
        }
        let skillsDir = (projectRoot as NSString).appendingPathComponent(".claude/skills")
        for skill in DefaultSkills.all {
            let dir = (skillsDir as NSString).appendingPathComponent(skill.name)
            for file in skill.files {
                let f = (dir as NSString).appendingPathComponent(file.relativePath)
                if fm.fileExists(atPath: f) { out.append(f) }
            }
        }
        return out
    }

    @MainActor
    @discardableResult
    public static func initialize(
        projectRoot: String,
        overwriteDefaults: Bool = false
    ) -> [String] {
        let fm = FileManager.default
        var written: [String] = []

        // 1. .orchestrator/runs/ — per-project run-configuration JSON files.
        //    Committed to the repo; never seeded with defaults (the user
        //    creates configs via the sidebar or the import-from-package.json
        //    flow).
        let runsDir = (projectRoot as NSString)
            .appendingPathComponent(".orchestrator/runs")
        ensureDir(at: runsDir, fm: fm)

        // PRDs and tasks are intentionally NOT scaffolded here — PRD_34 /
        // ADR_0008 moved them into the app-global SQLite kanban store.
        // `KanbanImporter` handles any legacy `.orchestrator/prds/` or
        // `.orchestrator/tasks/` trees by quarantining them into
        // `.orchestrator/legacy/<ISO8601>/` on first launch; this
        // initializer must not (re-)create those dirs, or the importer's
        // one-shot guard would re-trigger every init.

        // 3. .claude/ and .claude/agents/ — Claude Code's subagent home.
        let claudeDir = (projectRoot as NSString).appendingPathComponent(".claude")
        ensureDir(at: claudeDir, fm: fm)
        let agentsDir = (claudeDir as NSString).appendingPathComponent("agents")
        ensureDir(at: agentsDir, fm: fm)

        // 4. Write bundled default subagents. By default, skip any file that
        //    already exists so the user's edits stay. `overwriteDefaults`
        //    flips this — the file IS overwritten even if it exists, but
        //    only for names we ship a default for. User-added subagents
        //    (anything not in DefaultSubagents.all) are untouched either way.
        for (name, content) in DefaultSubagents.all {
            let file = (agentsDir as NSString).appendingPathComponent("\(name).md")
            if fm.fileExists(atPath: file), !overwriteDefaults { continue }
            do {
                _ = try SubagentFrontmatterParser.validate(content)
            } catch {
                Log.info("ProjectInitializer: bundled default '\(name)' failed validation: \(error.localizedDescription)")
                continue
            }
            do {
                try content.write(to: URL(fileURLWithPath: file), atomically: true, encoding: .utf8)
                written.append(file)
            } catch {
                Log.info("ProjectInitializer: write \(file) failed: \(error)")
            }
        }

        // 4a. Delete bundled defaults we no longer ship.
        for name in DefaultSubagents.retired {
            let file = (agentsDir as NSString).appendingPathComponent("\(name).md")
            if fm.fileExists(atPath: file) { try? fm.removeItem(atPath: file) }
        }

        // 4b. .claude/skills/<name>/ — the bundled default skills, each a
        //     SKILL.md plus optional sibling files. Per file
        //     (`DefaultSkillsSync`): a missing file is written, an older
        //     shipped version nobody edited is replaced with the current
        //     one, and a user-edited file stays unless `overwriteDefaults`.
        written += DefaultSkillsSync.sync(projectRoot: projectRoot, overwriteEdited: overwriteDefaults).changed

        // 5. Install the SessionStart hook so Claudes spawned in this project
        //    report their session-id back. Idempotent.
        ClaudeTerminal.ensureProjectHook(at: projectRoot)

        // No `.mcp.json`: the `orchestrator` MCP server is injected per
        // launch by `ClaudeTerminal.launchCommand` (`--mcp-config`), so a
        // worktree never gets a config diff unrelated to its work.
        return written
    }

    /// Mirror the parent checkout's project-local Claude files into a fresh
    /// worktree: `.claude/agents/*.md`, `.claude/skills/**`, and
    /// `.claude/prompt-extension.md`. `initialize` only seeds the BUNDLED
    /// defaults, and `.claude/` is commonly gitignored, so a worktree would
    /// otherwise boot a `--agent` that only exists in the main checkout (any
    /// user-authored agent or skill).
    /// Copy-if-missing: files git already put in the worktree, and anything
    /// `initialize` wrote, are left alone. Returns the paths copied.
    @discardableResult
    public static func mirrorLocalClaudeFiles(from sourceRoot: String, into targetRoot: String) -> [String] {
        let fm = FileManager.default
        var copied: [String] = []
        let relatives = ["agents", "skills", "prompt-extension.md"]
        for rel in relatives {
            let src = (sourceRoot as NSString).appendingPathComponent(".claude/\(rel)")
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: src, isDirectory: &isDir) else { continue }
            let files: [String]
            if isDir.boolValue {
                guard let e = fm.enumerator(atPath: src) else { continue }
                files = (e.allObjects as? [String] ?? [])
                    .filter { !($0 as NSString).lastPathComponent.hasPrefix(".DS_Store") }
                    .map { (src as NSString).appendingPathComponent($0) }
                    .filter { path in
                        var d: ObjCBool = false
                        return fm.fileExists(atPath: path, isDirectory: &d) && !d.boolValue
                    }
            } else {
                files = [src]
            }
            for file in files {
                let suffix = String(file.dropFirst(sourceRoot.count))
                let dest = targetRoot + suffix
                if fm.fileExists(atPath: dest) { continue }
                ensureDir(at: (dest as NSString).deletingLastPathComponent, fm: fm)
                do {
                    try fm.copyItem(atPath: file, toPath: dest)
                    copied.append(dest)
                } catch {
                    Log.info("ProjectInitializer: mirror \(file) → \(dest) failed: \(error)")
                }
            }
        }
        return copied
    }

    /// The `orc` every spawned agent's `--mcp-config` points at: the one
    /// beside the running executable → `$ORCHESTRATOR_BIN` → bare `orc`.
    /// The sibling wins so a test or dev bundle launched from an
    /// Orchestrator terminal (which exports the live app's
    /// `ORCHESTRATOR_BIN`) still hands its agents its own `orc` and its own
    /// tools; the env var is for runs without a sibling (`swift run`, an
    /// adopted session).
    static func resolveOrcBinary() -> String {
        resolveOrcBinary(sibling: Shell.orcBinaryPath(), environment: ProcessInfo.processInfo.environment) ?? "orc"
    }

    /// The pure resolution behind `resolveOrcBinary()` (and
    /// `BrowserExtensionInstaller.resolveOrcBinary`): `sibling` is the
    /// executable `orc` next to the app binary when there is one.
    static func resolveOrcBinary(sibling: String?, environment: [String: String]) -> String? {
        if let sibling, !sibling.isEmpty { return sibling }
        if let envBin = environment["ORCHESTRATOR_BIN"], !envBin.isEmpty { return envBin }
        return nil
    }

    private static func ensureDir(at path: String, fm: FileManager) {
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            return
        }
        do {
            try fm.createDirectory(
                atPath: path,
                withIntermediateDirectories: true,
                attributes: nil
            )
        } catch {
            Log.info("ProjectInitializer: createDirectory(\(path)) failed: \(error)")
        }
    }

}
