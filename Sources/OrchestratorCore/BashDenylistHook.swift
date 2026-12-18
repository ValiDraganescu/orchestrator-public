import Foundation
import OrchestratorShared

/// Installs the shared artifacts behind the Bash-command denylist hook:
/// a checker script plus an editable denylist of dangerous command
/// patterns, both under the app-owned
/// `~/Library/Application Support/<AppName>/hooks/` directory. Every
/// Orchestrator-managed project gets a `PreToolUse` hook (matcher
/// `Bash`) pointing at the script — seeded by
/// `ClaudeTerminal.ensureProjectHook` alongside the SessionStart/Stop
/// hooks — so a Claude about to run a matching command is denied
/// before execution, with the matched pattern fed back as the reason.
///
/// Ownership split mirrors the rest of the seeding machinery:
/// - the **script** is app-owned — rewritten whenever the bundled
///   content changes, so upgrades propagate;
/// - the **denylist** is user-owned — written once when missing,
///   never overwritten, so pattern edits survive. Edits apply on the
///   next command (the script re-reads the file every invocation).
///
/// The checker fails open by design: missing denylist, unreadable
/// file, or empty command → allow silently. It needs nothing outside
/// macOS (`plutil` reads the JSON, bash escapes the reply): it used jq
/// until 2026-12-18, and on a Mac without jq it let everything through. String
/// matching runs over the whole command, so a harmless command that
/// *contains* a dangerous phrase (`echo "DROP TABLE"`) is denied too
/// — the safe failure direction.
public enum BashDenylistHook {
    public static let scriptName = "block-dangerous-bash.sh"
    public static let denylistName = "bash-denylist.txt"

    /// `~/Library/Application Support/<AppName>/hooks` — namespaced via
    /// `AppSupportNamespace` so the OrchestratorTest bundle stays
    /// isolated from the live app (same rule as state.json / sockets /
    /// logs / vault).
    public static func sharedHooksDir() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.homeDirectoryForCurrentUser
        return base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("hooks", isDirectory: true)
            .path
    }

    /// Install (or refresh) the script and seed the denylist if absent.
    /// Best-effort: failures are logged and the deterministic script
    /// path is still returned so the settings entry stays stable.
    /// Returns the script's absolute path.
    @discardableResult
    public static func installShared(into dir: String? = nil) -> String {
        let fm = FileManager.default
        let hooksDir = dir ?? sharedHooksDir()
        let scriptPath = (hooksDir as NSString).appendingPathComponent(scriptName)
        let denylistPath = (hooksDir as NSString).appendingPathComponent(denylistName)

        do {
            try fm.createDirectory(atPath: hooksDir, withIntermediateDirectories: true)
        } catch {
            Log.info("BashDenylistHook: cannot create \(hooksDir): \(error)")
            return scriptPath
        }

        // Script: app-owned. Rewrite only when content differs (keeps
        // mtime stable across idempotent re-seeds); always re-assert +x.
        let script = scriptContent(denylistPath: embeddedDenylistPath(for: dir, absolute: denylistPath))
        let existing = try? String(contentsOfFile: scriptPath, encoding: .utf8)
        if existing != script {
            do {
                try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
            } catch {
                Log.info("BashDenylistHook: write \(scriptPath) failed: \(error)")
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)

        // Denylist: user-owned. Seed once, never overwrite.
        if !fm.fileExists(atPath: denylistPath) {
            do {
                try starterDenylist.write(toFile: denylistPath, atomically: true, encoding: .utf8)
            } catch {
                Log.info("BashDenylistHook: write \(denylistPath) failed: \(error)")
            }
        }

        return scriptPath
    }

    /// The path baked into the script's `denylist=` line. Production
    /// installs embed a `$HOME`-relative form (resolves for the current
    /// user even if the home directory string ever changes); explicit
    /// `into:` installs (tests) embed the literal absolute path.
    private static func embeddedDenylistPath(for dir: String?, absolute: String) -> String {
        guard dir == nil else { return absolute }
        return "$HOME/Library/Application Support/\(AppSupportNamespace.name)/hooks/\(denylistName)"
    }

    /// The PreToolUse checker. Reads the hook's stdin JSON, extracts
    /// `.tool_input.command`, and denies on the first denylist match by
    /// emitting the PreToolUse deny JSON with the matched pattern in
    /// the reason. Patterns are extended regex, matched
    /// case-insensitively against the full command string; `#` comments
    /// and blank lines are skipped; the last comment above the matched
    /// pattern is added to the reason, so a line can say what to do
    /// instead. Depends on macOS's `plutil` and `grep -E` only.
    static func scriptContent(denylistPath: String) -> String {
        """
        #!/bin/bash
        input=$(cat)
        cmd=$(printf '%s' "$input" | /usr/bin/plutil -extract tool_input.command raw -o - - 2>/dev/null)
        [ -z "$cmd" ] && exit 0

        # A JSON string's inside: backslashes, quotes and tabs escaped (a
        # pattern or a note is one line).
        json() { local s=${1//\\\\/\\\\\\\\}; s=${s//\\"/\\\\\\"}; s=${s//$'\\t'/\\\\t}; printf '%s' "$s"; }

        denylist="\(denylistPath)"
        [ -r "$denylist" ] || exit 0

        while IFS= read -r pattern || [ -n "$pattern" ]; do
          case "$pattern" in
            '') continue ;;
            \\#*) note="${pattern#\\#}"; note="${note# }"; continue ;;
          esac
          if printf '%s' "$cmd" | grep -qiE -- "$pattern"; then
            reason="Blocked by bash-denylist pattern: $pattern"
            [ -n "$note" ] && reason="$reason ($note)"
            printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\\n' "$(json "$reason")"
            exit 0
          fi
        done < "$denylist"
        exit 0

        """
    }

    /// Starter patterns. ERE, no lookahead — `--force(\s|$)`
    /// deliberately does NOT match `--force-with-lease`.
    static let starterDenylist = """
        # filesystem destruction
        rm\\s+(-[a-z]*\\s+)*-[a-z]*[rf][a-z]*[rf][a-z]*\\s+([/~]|\\*)
        rm\\s+.*--no-preserve-root
        mkfs
        dd\\s+.*of=/dev/
        >\\s*/dev/(sd|disk|nvme)
        chmod\\s+(-[a-z]+\\s+)*777\\s+/

        # git history / remote destruction
        git\\s+push\\s+.*(--force(\\s|$)|\\s-f(\\s|$))
        git\\s+reset\\s+--hard
        git\\s+clean\\s+.*-[a-z]*f

        # database destruction
        drop\\s+(table|database|schema)
        truncate\\s+table

        # system state
        \\bshutdown\\b
        \\breboot\\b
        launchctl\\s+(unload|remove)

        # pipe-to-shell from the network
        (curl|wget)\\s+[^|]*\\|\\s*(sudo\\s+)?(ba|z)?sh

        # opening Orchestrator Lab in front takes the user's keyboard focus: use make lab-reopen, or scripts/lab-open.sh with open -g
        (^|[;&|[:space:]])open[[:space:]]+(-[a-fh-z]+[[:space:]]+)*([^-;&|[:space:]][^;&|]*)?OrchestratorLab

        """
}
