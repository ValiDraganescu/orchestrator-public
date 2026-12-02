import AppKit
import OrchestratorCore
import SwiftTerm
import SwiftUI

/// Runs one login command (`claude auth login …`, `grok login`) in an
/// embedded terminal for a profile's login sheet.
///
/// A real PTY, not a piped subprocess: without a TTY the CLIs fall back to
/// a manual "paste the code here" flow; with one they open the browser and
/// catch the OAuth callback themselves. The terminal also shows any prompt
/// a CLI adds later without us having to model it.
struct LoginCommandTerminal: NSViewRepresentable {
    /// Executed as `exec <command>` through the login shell, so rc files
    /// build the PATH that finds the CLI (nvm, nix, ~/.local/bin).
    let command: String
    let environment: [String: String]
    let directory: String
    let onExit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onExit: onExit) }

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: 300))
        let term = TerminalHostView(frame: container.bounds)
        term.autoresizingMask = [.width, .height]
        term.configureAppearance()
        term.processDelegate = context.coordinator
        container.addSubview(term)
        context.coordinator.terminal = term

        let env = environment
            .merging(["TERM": "xterm-256color", "COLORTERM": "truecolor"]) { _, new in new }
            .map { "\($0.key)=\($0.value)" }
        let shell = Shell.loginShellPath()
        term.startProcess(
            executable: shell,
            args: ["-l", "-c", "exec \(command)"],
            environment: env,
            execName: Shell.loginArgv0(for: shell),
            currentDirectory: directory
        )
        DispatchQueue.main.async { term.window?.makeFirstResponder(term) }
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        // Closing the sheet mid-login must not leave the CLI waiting on a
        // callback port forever.
        coordinator.terminal?.terminateProcessGroup()
    }

    final class Coordinator: LocalProcessTerminalViewDelegate {
        let onExit: () -> Void
        weak var terminal: TerminalHostView?
        init(onExit: @escaping () -> Void) { self.onExit = onExit }

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            DispatchQueue.main.async { self.onExit() }
        }
        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    }
}
