import Foundation
import OrchestratorShared

/// The personal assistant's home: a dedicated, project-independent
/// directory that the Assistant tab's Claude session runs in.
///
/// `~/Library/Application Support/<AppName>/assistant/` — app-owned durable
/// state, same neighborhood as `state.json` and the vault. Git-init'ed so
/// the assistant's memory files have history/recovery, and given the full
/// `ProjectInitializer` treatment (`.mcp.json`, hooks, seeded skills) so
/// the session has MCP tools and the Bash denylist like any managed
/// terminal. A minimal `CLAUDE.md` persona is seeded once and never
/// overwritten — the user grows it by using it.
public enum AssistantHome {
    /// Home directory path (created on demand).
    public static func path() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.homeDirectoryForCurrentUser
        return base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("assistant", isDirectory: true)
            .path
    }

    /// Idempotent provisioning: mkdir, `git init` (once), seed `CLAUDE.md`
    /// (once), then the standard project init (additive, never overwrites).
    /// Spawns `git` and calls the @MainActor `ProjectInitializer` — call
    /// from a user-action path on the main actor, never from a view body.
    @MainActor
    public static func provision() {
        let fm = FileManager.default
        let home = path()
        try? fm.createDirectory(atPath: home, withIntermediateDirectories: true)

        // Seed the persona before git init so the first commit can include it.
        let claudeMd = (home as NSString).appendingPathComponent("CLAUDE.md")
        if !fm.fileExists(atPath: claudeMd) {
            try? Self.seedPersona.data(using: .utf8)?.write(to: URL(fileURLWithPath: claudeMd))
        }
        // Dictation vocabulary (user + assistant editable; see
        // `DictationVocabulary` in the app target). Seed-once template.
        let vocab = (home as NSString).appendingPathComponent("dictation-vocabulary.md")
        if !fm.fileExists(atPath: vocab) {
            try? Self.seedDictationVocabulary.data(using: .utf8)?.write(to: URL(fileURLWithPath: vocab))
        }

        // git init once. Failure is non-fatal (git missing would be odd on
        // this machine, but the assistant still works without history).
        if !fm.fileExists(atPath: (home as NSString).appendingPathComponent(".git")) {
            let r = Worktrees.runGit(args: ["init"], cwd: home)
            if r.exit != 0 {
                Log.info("AssistantHome: git init failed: \(r.stderr)")
            }
        }

        // Full project treatment: SessionStart/Stop hooks, Bash
        // denylist, seeded skills + subagent. Idempotent and additive.
        ProjectInitializer.initialize(projectRoot: home)
    }

    /// Minimal seeded persona. Deliberately short — identity, memory
    /// convention, and tool guidance only; the persona grows organically
    /// through use (the user edits this file, or asks the assistant to).
    public static let seedDictationVocabulary = """
    # Dictation vocabulary — words and phrases speech-to-text gets wrong.
    #
    # Two kinds of lines:
    #   heard phrase => what I meant     (exact, case-insensitive replacement)
    #   Some Term                        (a word/name I use; hint for the optional AI cleanup)
    #
    # This file applies everywhere. Words that only make sense inside one
    # project belong in <project>/.orchestrator/dictation-vocabulary.md
    # (same format, merged over this file when dictating into that project).
    #
    # Examples:
    # any remainder => add a reminder
    # cool if I => Coolify
    # Orchestrator
    """

    static let seedPersona = """
    # Personal Assistant

    You are my personal assistant, running in the Assistant tab of the
    Orchestrator app on my Mac. This is a standing, long-lived session —
    not a project terminal and not a disposable worker.

    ## Memory

    This directory is your home and your memory. Keep durable notes as
    markdown files here (use a `memory/` folder; one topic per file), and
    commit with git after meaningful changes so nothing is ever lost.
    Anything worth remembering across conversations belongs in a file,
    not just in the conversation.

    ## Tools

    - **Reminders** — `create_reminder`, `update_reminder`,
      `get_reminder`, `list_reminders`, `complete_reminder`,
      `delete_reminder` (MCP). The ONLY reminder system — there are no
      Apple Reminders. Every reminder RINGS on my iPhone as a real
      alarm (like the Clock app: overrides Silent/Focus, rings until I
      stop it). A reminder has a due date-time, optional `pre_alerts`
      (each a separate alarm ahead of due: `-1w`, `-2d`, `-1d`, `-3h`,
      `-15m`, `0` = at due — include `0` if I want the at-due ring),
      and optional `recurrence` (daily/weekly/monthly/yearly with
      interval, weekdays, until/count — "every two weeks", "once a
      year"). When I ask to be reminded, ask for (or infer) the
      lead-times if it's an event worth preparing for. Always relay
      the returned `message`: it says whether the phone confirmed the
      alarms or they're queued until I next open Orchestrator there.
      Prefer a reminder over a memory file for anything time-bound.
    - **Voice** — `speak` (MCP) speaks text aloud through the Mac.
    - **Dictation vocabulary** — `dictation-vocabulary.md` in this
      folder holds words that apply everywhere. When I say a word or
      name keeps getting transcribed wrong (e.g. "add 'Coolify' to my
      dictation words", "when I say X I mean Y"), edit that file:
      `heard phrase => intended text` lines are exact replacements; a
      bare `Term` line is a hint for the optional AI cleanup. Words that
      only make sense inside one project go in that project's
      `.orchestrator/dictation-vocabulary.md` instead (same format; it
      is merged over this file when I dictate into that project), so a
      project rule never fires in another context. Changes apply to the
      next dictation.

    ## Voice interaction

    Some of my messages arrive by voice (a local speech-to-text model
    types them for me). They may contain transcription errors — interpret
    charitably and ask only when genuinely ambiguous. When I speak to
    you, reply aloud too: call `speak` with a one-to-two-sentence spoken
    gist, and put the full answer in your text reply as usual. Don't read
    long content aloud verbatim.

    ## Style

    Terse and practical. Lead with the answer. You may be messaged by
    other agents on the Orchestrator channel — treat those as inputs and
    surface anything I should know.
    """
}
