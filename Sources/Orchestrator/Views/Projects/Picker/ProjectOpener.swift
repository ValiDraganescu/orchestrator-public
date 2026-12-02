import AppKit
import SwiftUI
import OrchestratorCore

/// Load / Create a project folder and select it. Used by the project
/// picker's footer and the empty Projects state.
@MainActor
enum ProjectOpener {
    /// "Load": pick an existing folder and open it as a project.
    static func pickAndAddRoot(state: AppState, store: TerminalStore) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose a project folder"
        panel.message = "Pick the root folder of the project you want to open in Orchestrator."
        panel.begin { response in
            guard response == .OK, let url = panel.urls.first else { return }
            let path = url.path
            var isDir: ObjCBool = false
            let fm = FileManager.default
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                  fm.isReadableFile(atPath: path) else {
                let alert = NSAlert()
                alert.messageText = "Cannot open folder"
                alert.informativeText = "The selected path is not a readable directory:\n\(path)"
                alert.alertStyle = .warning
                alert.runModal()
                return
            }
            Task { @MainActor in
                registerRoot(at: path, state: state, store: store)
            }
        }
    }

    /// "Create" flow: pick a parent folder, prompt for a project name,
    /// create `<parent>/<name>`, then open it as a project. The new
    /// folder is created on disk (`addRoot` → `ProjectInitializer` seeds
    /// `.claude/`, `.mcp.json`, hooks against it). If the folder already
    /// exists it is opened in place rather than failing.
    static func createAndAddRoot(state: AppState, store: TerminalStore) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose parent folder"
        panel.message = "Pick the folder the new project folder will be created in."
        panel.begin { response in
            guard response == .OK, let parentURL = panel.urls.first else { return }
            Task { @MainActor in
                promptForProjectName(parentURL: parentURL, state: state, store: store)
            }
        }
    }

    /// Name prompt for the Create flow: a project name and an optional git
    /// repository URL. With a URL the folder is `git clone`d (off main) and
    /// the name may be left empty (it comes from the URL); without one the
    /// folder is created empty. Validates against path separators.
    private static func promptForProjectName(parentURL: URL, state: AppState, store: TerminalStore) {
        let alert = NSAlert()
        alert.messageText = "New Project"
        alert.informativeText = "Create a project folder in:\n\(parentURL.path)\n\nPaste a git repository URL to clone it there, or leave it empty for an empty folder."
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")

        let urlField = NSTextField(frame: NSRect(x: 0, y: 30, width: 300, height: 24))
        urlField.placeholderString = "Git repository URL (optional)"
        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        nameField.placeholderString = "project-name"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 54))
        box.addSubview(urlField)
        box.addSubview(nameField)
        urlField.nextKeyView = nameField
        nameField.nextKeyView = urlField
        alert.accessoryView = box
        alert.window.initialFirstResponder = urlField
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let repo = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty, !repo.isEmpty { name = folderName(fromRepository: repo) }
        guard !name.isEmpty, !name.contains("/"), name != "." && name != ".." else {
            warn("Invalid project name",
                 repo.isEmpty ? "Enter a non-empty name without “/”."
                              : "Couldn’t take a folder name from the URL. Enter a name without “/”.")
            return
        }

        let path = parentURL.appendingPathComponent(name).path
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: path, isDirectory: &isDir)

        if !repo.isEmpty {
            // `git clone` wants a missing or empty target folder.
            if exists {
                let empty = isDir.boolValue && ((try? fm.contentsOfDirectory(atPath: path))?.isEmpty ?? false)
                guard empty else {
                    warn("Cannot clone", "Something already exists at:\n\(path)\n\nPick another name.")
                    return
                }
            }
            clone(repo, into: path, state: state, store: store)
            return
        }

        if exists {
            // Already there — open in place rather than clobber.
            guard isDir.boolValue else {
                warn("Cannot create project", "A file already exists at:\n\(path)")
                return
            }
        } else {
            do {
                try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
            } catch {
                warn("Cannot create project folder", "\(path)\n\n\(error.localizedDescription)")
                return
            }
        }
        registerRoot(at: path, state: state, store: store)
    }

    /// `https://host/org/repo.git`, `git@host:org/repo.git`, `…/repo/` → `repo`.
    static func folderName(fromRepository repo: String) -> String {
        var s = repo
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        let last = s.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        return last.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs `git clone <repo> <path>` off main with a small progress panel,
    /// then opens the clone as a project. Output goes to a log in the temp
    /// folder; on failure its tail is shown. Prompts are off
    /// (`GIT_TERMINAL_PROMPT=0`): the user's credential helper or SSH agent
    /// has to answer, there is no terminal to type a password into.
    private static func clone(_ repo: String, into path: String, state: AppState, store: TerminalStore) {
        let panel = CloneProgressPanel(repo: repo, path: path)
        panel.show()
        Task { @MainActor in
            let result: Result<LoggedProcess.Outcome, CloneError> = await Task.detached {
                guard let git = Worktrees.gitExecutable()?.path else {
                    return .failure(CloneError(message: "git was not found on this Mac."))
                }
                var env = ProcessInfo.processInfo.environment
                env["GIT_TERMINAL_PROMPT"] = "0"
                let log = (NSTemporaryDirectory() as NSString)
                    .appendingPathComponent("orchestrator-clone-\(UUID().uuidString).log")
                do {
                    let outcome = try await LoggedProcess.run(
                        git, ["clone", "--progress", "--", repo, path],
                        environment: env, cwd: (path as NSString).deletingLastPathComponent,
                        log: log, timeout: 30 * 60)
                    return .success(outcome)
                } catch {
                    return .failure(CloneError(message: "\(error)"))
                }
            }.value
            panel.close()
            switch result {
            case .success(let outcome) where outcome.status == 0 && !outcome.timedOut:
                registerRoot(at: path, state: state, store: store)
            case .success(let outcome):
                warn(outcome.timedOut ? "Clone timed out" : "Clone failed",
                     "\(repo)\n\n\(outcome.logTail)")
            case .failure(let error):
                warn("Clone failed", "\(repo)\n\n\(error.message)")
            }
        }
    }

    private struct CloneError: Error { let message: String }

    private static func warn(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = .warning
        alert.runModal()
    }

    /// Shared tail for both Load and Create: switch to an already-open
    /// project, or register a new `RootProject` for `path` and select it.
    /// `addRoot` runs `ProjectInitializer` against the path.
    private static func registerRoot(at path: String, state: AppState, store: TerminalStore) {
        if let existing = store.roots.first(where: { $0.cwd == path }) {
            // Switching to an already-open project is a genuine
            // use — route through the chokepoint so it counts.
            state.selectRoot(existing.id, store: store)
            let alert = NSAlert()
            alert.messageText = "Project already open"
            alert.informativeText = "\(path)\n\nSwitched to the existing project."
            alert.alertStyle = .informational
            alert.runModal()
            return
        }
        do {
            let root = try store.addRoot(at: path)
            // Post-`addRoot` auto-select: opening a project is
            // not "using" it — `isPostAddRoot` suppresses the
            // usage-count increment.
            state.selectRoot(root.id, isPostAddRoot: true, store: store)
        } catch let err as ProjectSocketPathError {
            let alert = NSAlert()
            alert.messageText = "Cannot open project"
            alert.informativeText = err.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Cannot open project"
            alert.informativeText = "\(error)"
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
}
