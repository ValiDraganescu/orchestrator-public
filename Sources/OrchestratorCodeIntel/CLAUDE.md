# OrchestratorCodeIntel

Code intelligence for the file viewer's editor, one per worktree: the language servers VS Code and Neovim use, plus our own tree-sitter index. The editor talks to it only through `EditorIntelligence` (OrchestratorSyntax), so the editor stays free of processes and protocols; the completion UI is in `Sources/OrchestratorSyntax/CLAUDE.md` → Completion.

## One workspace per worktree (`Workspace/`)

- `CodeWorkspaces.shared.workspace(for:)`: one `CodeWorkspace` per checkout path (`realpath`), app-wide. Two worktrees of one project never share a server, an index or a document. The file viewer (`FileTreeModel.codeIntelligence`), the worktree picker's badge and the sidebar footer all ask for the same one.
- **Activation.** The picked checkout is indexed (`.task(id:)` in `ProjectWorkspaceSidebar.filesZone`); opening a file indexes its checkout too. Other worktrees show "Not indexed" until picked.
- **Putting away.** A 2-minute sweep stops a workspace's servers after 15 minutes with no open document and no use, and drops it (index from memory; the disk cache stays) after an hour. `forget` on worktree cleanup (`WorktreeActions.finish`) stops everything and deletes its index cache.
- **Documents.** `documentOpened` / `documentChanged(replacing:with:)` / `documentClosed`, in order, from `CodeEditor`'s `didProcessEditing` observer (every edit path: typing, reload, Format, completion). A `LineIndex` per document turns UTF-16 offsets into LSP positions and is updated edit by edit, so an incremental `didChange` range is given in the previous text without keeping it. Several editors on one file share it (`editors` count).
- **Render safety.** `documentOpened` is called from the editor's view update: what publishes (activating the index, starting a server) waits for the next run-loop turn.

## Completion order (`CodeWorkspace.complete`)

1. The language's server, when ready: `textDocument/completion` (10s timeout), items converted to `CodeCompletion` (ranges from `textEdit` / `InsertReplaceEdit` / `itemDefaults.editRange`, snippet format, commit characters, deprecated tag, label details). Raw items are kept for `completionItem/resolve`. The resolve answer replaces the insert text and format too: typescript-language-server adds a function's call snippet only there.
2. Without a server answer (none for the language, starting, installing, failed, or no items): the index's names starting with the typed letter (member names after a dot), this document's words (`WordCompletions`), the language's keywords. The footer of the list says why ("TypeScript is starting…", the server's own progress).

## Language servers (`LSP/`, `Servers/`)

- `RPCConnection`: JSON-RPC 2.0 over stdio with `Content-Length` framing, our own (~200 lines). **Every message is written in send order on one serial queue**, and a request goes on that queue before its caller suspends: a completion asked right after a `didChange` always reaches the server after it. ChimeHQ's `JSONRPCSession` (evaluated) sends each request from a detached task, which can overtake the `didChange` of the `.` just typed. Its typed connection also drops server requests it can't decode, which would leave a server waiting. Every server request is answered (`workspace/configuration` from the spec's settings, `window/workDoneProgress/create`, null for the rest).
- `LanguageServer` (one per worktree × server): find or install → start in the worktree (`Toolchain.environment`) → `initialize` (90s; utf-16 positions, snippet / resolve / insert-replace / label-details completion, work-done progress) → `initialized` + `didChangeConfiguration` → ready, open documents re-sent. `$/progress` becomes `work` (the server's own indexing, shown in the status). It restarts after a crash, at most 3 times in 3 minutes, then stays failed. Logs: `code-intel/logs/<server>-<worktree key>.log` (stderr).
- `ServerCatalog`: the servers and exact pins (mason-registry's recipes): typescript-language-server 6.0.3 + typescript 6.0.3 (TypeScript 7 dropped `lib/tsserver.js`; the worktree's own `node_modules/typescript` is used when it has one), pyright 1.1.414, vscode-langservers-extracted 4.10.0 (CSS, HTML, JSON), yaml-language-server 1.25.0, bash-language-server 5.8.1, dockerfile-language-server-nodejs 0.15.0; sourcekit-lsp (PATH, then `xcrun --find`), rust-analyzer, gopls from the machine. SQL, TOML and Markdown have none (index / words only).
- `ServerInstaller`: npm servers install on first need into `code-intel/servers/<packages>/` with pnpm (npm when there is none), `--save-exact --ignore-scripts`, one install per package set however many worktrees ask; `installed.json` marks it done. `CodeIntelSettings.autoInstall` (`UserDefaults` `codeIntel.autoInstallServers`, on; the status popover's checkbox) turns it off.
- `Toolchain`: the login shell's PATH (`Shell.loginShellPATH`, resolved off main) plus nix / cargo / go folders, the newest Node under `~/.nvm` first on PATH (servers want ≥ 22, whatever a project's `.nvmrc` says), Orchestrator's own `ORCHESTRATOR_*` / `CLAUDE_CODE_*` variables removed.
- File changes on disk (`FileEventStream`, a `CheckoutWatcher` subscription: Core, `CheckoutWatch/CLAUDE.md`; nothing git ignores is watched) go to ready servers as `workspace/didChangeWatchedFiles`, except files open in an editor.

## The index (`Index/SymbolIndex`)

- Every file of the checkout's listing (`FileIndex.load`, git's view) in a language with a `navigation.scm` (JS / TS / TSX, Python, Go, Rust, Swift, Bash), up to 1 MB, minified files skipped: parsed in parallel (CPU count − 2 workers, utility priority), its non-local declarations kept (`SymbolExtractor`: name, kind, line, member or not).
- `NameTable` per language family (JS / TS / TSX together): names bucketed by lower-cased first letter, member names apart, each with its commonest kind, count and first file.
- Cached per worktree in `code-intel/indexes/<folder>-<fnv hash>.plist` (binary plist, versioned): a relaunch re-reads only files whose size or modification date changed. A full pass re-checks the disk at most every 5 minutes; the watcher applies changes 300 ms after they settle and saves 10 s later.
- Measured on this repo in the Lab: 1,572 files, 59,200 declarations, restored from the cache at launch with no visible pass.

## Status (`Sources/Orchestrator/Views/Projects/CodeIntel/`)

- `CodeIntelBadge` on every worktree row and the picker button: spinner + percent while indexing or a server works, a dot when ready, a hollow dot before it was indexed, a warning when a server can't run. Tooltip: the counts and each server's state.
- `CodeIntelFooter` in the sidebar for the picked checkout ("Indexed · 1,572 files · 59,200 symbols · TypeScript ready"), opening `CodeIntelDetails`: the index (state, progress, counts, when, how long, Rebuild) and each server (version, state, its own progress, why it can't run, Restart, its log), and the auto-install checkbox.
- Spinners are native `ProgressView`s (Core Animation), never a looping SwiftUI animation.

## Checked in the Lab (2026-11-20)

TypeScript (members with JSDoc, globals, an auto-import from another file with the import line added and the call inserted as a snippet, typing over the placeholder, Tab to its end), Swift through sourcekit-lsp (members with types), ⌃Space and Esc, the index restored from cache, the server installed with pnpm in about 2 s. Not checkable from an agent: undo of a completion (menu commands need the Lab to be the active app).
