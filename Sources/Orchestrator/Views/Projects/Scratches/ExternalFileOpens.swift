import AppKit
import OrchestratorCore

/// Files handed to the app by Finder (Open With ▸ Orchestrator, a drop on
/// the Dock icon, `open -a Orchestrator file.toml`). Every New Scratch File
/// language is declared in `Resources/Info.plist` (Alternate rank, so the
/// app is offered but never made the default). Each file opens like a
/// scratch, in the most recently active window's current project
/// (`AppState.openExternalFile`).
///
/// On a cold launch the files arrive before any window has bound its
/// `AppState`, so they wait here until `OrchestratorWindow` calls `flush()`.
@MainActor
final class ExternalFileOpens {
    static let shared = ExternalFileOpens()

    private var pending: [String] = []

    func open(_ urls: [URL]) {
        pending += urls.filter(\.isFileURL).map(\.path)
        flush()
    }

    /// Opens what's waiting in the active window. Called by the app
    /// delegate and by every window once its `AppState` is bound.
    func flush() {
        // A window registers only after binding its state (`OrchestratorWindow`).
        guard !pending.isEmpty, let state = WindowStates.shared.active else { return }
        let paths = pending
        pending = []
        NSApp.activate(ignoringOtherApps: true)
        if let window = WindowStates.shared.window(for: state) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        // One viewer per checkout: several files at once leave the last
        // one open (each joins the tree's recent files, so ⇧⇧ lists them).
        var opened = false
        for path in paths where state.openExternalFile(path) { opened = true }
        if !opened { Self.explainNoProject(paths) }
    }

    private static func explainNoProject(_ paths: [String]) {
        let alert = NSAlert()
        alert.messageText = "Open a project first"
        alert.informativeText = "Orchestrator opens a file in a project's file viewer. Add a project, then open \((paths.first as NSString?)?.lastPathComponent ?? "the file") again."
        alert.runModal()
    }
}
