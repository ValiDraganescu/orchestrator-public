import Foundation

/// What `orc agent-state` relays about one finished tool call (PostToolUse), for knowledge
/// base analytics and the homework check's read list: the file a file tool touched, a
/// search's pattern, and every Bash command (D5 of `features/homework-check/decisions.md`).
/// The app parses a command for file names and drops it; analytics stores only a command
/// that contains the text `knowledge`.
///
/// Claude Code names its tools `Read`, `Edit`, … and the file `tool_input.file_path`. Grok
/// Build names them `read_file`, `search_replace`, … and sends `tool_input` under both
/// spellings. Its input keys, from payloads captured from grok 1.0.77: `read_file` names the
/// file `target_file`, `list_dir` the folder `target_directory`, `grep` sends `pattern` and
/// `path`, `write` and `search_replace` send `file_path`. Its Cursor preset's tools name the
/// file `path` (`~/.grok/docs/user-guide/10-hooks.md`, "Tool Name Aliases"). Both engines
/// come out here under Claude's names.
extension HookPayload {
    /// The longest values relayed, in characters.
    public static let filePathLimit = 1024
    public static let patternLimit = 500
    public static let commandLimit = 1000

    private enum ToolKind { case file, search, shell }

    private static let tools: [String: (name: String, kind: ToolKind)] = [
        "Read": ("Read", .file), "Edit": ("Edit", .file), "Write": ("Write", .file),
        "MultiEdit": ("MultiEdit", .file), "NotebookEdit": ("NotebookEdit", .file),
        "Grep": ("Grep", .search), "Glob": ("Glob", .search), "Bash": ("Bash", .shell),
        // Grok Build, and its Cursor preset.
        "read_file": ("Read", .file), "search_replace": ("Edit", .file), "hashline_edit": ("Edit", .file),
        "write": ("Write", .file), "write_file": ("Write", .file), "StrReplace": ("Edit", .file),
        "EditNotebook": ("NotebookEdit", .file),
        "grep": ("Grep", .search), "list_dir": ("Glob", .search),
        "run_terminal_command": ("Bash", .shell), "Shell": ("Bash", .shell),
    ]

    public func dictionary(_ snake: String) -> [String: Any]? {
        for key in [snake, Self.camelCase(snake)] {
            if let v = raw[key] as? [String: Any] { return v }
        }
        return nil
    }

    /// The extra `agent_state` arguments for this event: `file_path`, `pattern`, `command`,
    /// `cwd`, and `tool_name` when the engine's name is not Claude's. Empty for any event but
    /// PostToolUse and any other tool.
    public func toolUseFields() -> [String: String] {
        guard eventName == "PostToolUse", let name = string("tool_name"), let tool = Self.tools[name] else { return [:] }
        let input = dictionary("tool_input") ?? [:]
        func value(_ keys: String...) -> String? {
            for key in keys {
                if let v = input[key] as? String, !v.isEmpty { return v }
            }
            return nil
        }
        let cwd = string("cwd")
        var out: [String: String] = [:]
        switch tool.kind {
        case .shell:
            guard let command = value("command") else { return [:] }
            out["command"] = String(command.prefix(Self.commandLimit))
            if let cwd { out["cwd"] = String(cwd.prefix(Self.filePathLimit)) }
        case .file, .search:
            var path = value("file_path", "filePath", "notebook_path", "notebookPath", "target_notebook",
                             "target_file", "target_directory", "path")
            // A search with no folder runs in the hook's cwd.
            if path == nil, tool.kind == .search { path = cwd }
            if let found = path, !found.hasPrefix("/"), let cwd {
                path = (cwd as NSString).appendingPathComponent(found)
            }
            if let path { out["file_path"] = String(path.prefix(Self.filePathLimit)) }
            if tool.kind == .search, let pattern = value("pattern", "glob_pattern", "globPattern", "query") {
                out["pattern"] = String(pattern.prefix(Self.patternLimit))
            }
        }
        if tool.name != name { out["tool_name"] = tool.name }
        return out
    }
}
