import AppKit
import SwiftUI
import OrchestratorCore

/// Inline root-rename trigger. Separate notification from
/// `SessionRename.begin` because the payload type is `RootProject.ID`
/// rather than `TerminalSession.ID` — keeping them distinct prevents
/// accidental cross-routing if the two ID spaces ever collide.
enum RootRename {
    static let begin = Notification.Name("orchestrator.beginRootRename")

    @MainActor
    static func beginRename(_ root: RootProject) {
        NotificationCenter.default.post(name: begin, object: root.id)
    }
}

/// Project-level actions behind `ProjectActionsMenuItems`.
@MainActor
enum ProjectActions {
    /// Seed whatever bundled defaults the project is missing (skills,
    /// subagents, hooks). Idempotent: never overwrites user edits, so it's
    /// the thing to run after an app update refreshes the defaults.
    static func reinitialize(_ root: RootProject) {
        let written = ProjectInitializer.initialize(projectRoot: root.cwd)
        Log.info("ProjectInitializer: re-init wrote \(written.count) default file(s) for \(root.cwd)")
        root.refreshLocalBranches()
        root.refreshCurrentBranch()
    }

    /// Close `root` and show its neighbour, so the window never sits on a
    /// project that no longer exists.
    static func close(_ root: RootProject, state: AppState, store: TerminalStore) {
        let ordered = store.orderedRoots
        let index = ordered.firstIndex { $0.id == root.id } ?? 0
        let rest = ordered.filter { $0.id != root.id }
        let next = rest.isEmpty ? nil : rest[min(index, rest.count - 1)]
        if state.selectedRootID == root.id { state.selectRoot(next?.id, store: store) }
        store.remove(root)
    }

    /// Confirm-and-overwrite-every-bundled-default flow for this project.
    /// Synchronous `NSAlert.runModal()` is the right pattern here — this
    /// fires from a context-menu Button, not a view body, so blocking the
    /// main thread on a modal is the AppKit-native shape. 
    /// `forceReinitialize` in `OrchestratorApp.swift`.
    static func forceReinitialize(_ root: RootProject) {
        let targets = ProjectInitializer.filesThatForceInitWouldOverwrite(projectRoot: root.cwd)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Force Re-initialize \(root.displayTitle)?"
        if targets.isEmpty {
            alert.informativeText = "No bundled default files exist yet for this project. A regular re-initialize would seed them — no user edits to overwrite. Continue?"
        } else {
            // Keep the file list out of `informativeText` — with many targets
            // it overflows the alert, pushing the action buttons off-screen.
            // Put the relative paths in a fixed-height scrollable accessory
            // view instead, so the alert (and its buttons) stay a stable size
            // and the list scrolls within it.
            alert.informativeText = "The following \(targets.count) file\(targets.count == 1 ? "" : "s") will be overwritten with Orchestrator's bundled defaults. Any edits you made to them will be lost. User-authored files (subagents or commands you added yourself) are NOT touched."
            let list = targets
                .map { "•  " + $0.replacingOccurrences(of: root.cwd + "/", with: "") }
                .joined(separator: "\n")
            alert.accessoryView = scrollableFileList(list)
        }
        alert.addButton(withTitle: targets.isEmpty ? "Initialize" : "Overwrite \(targets.count) file\(targets.count == 1 ? "" : "s")")
        alert.addButton(withTitle: "Cancel")

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        let written = ProjectInitializer.initialize(
            projectRoot: root.cwd,
            overwriteDefaults: true
        )
        Log.info("ProjectInitializer: force re-init wrote \(written.count) default file(s) for \(root.cwd)")
        // PRD_18: pair the re-init with a local-branches refresh so the
        // dispatcher / picker stay in sync with externally-mutated refs.
        root.refreshLocalBranches()
        // PRD_26: same trigger refreshes the branch-bar cache.
        root.refreshCurrentBranch()
    }

    /// Fixed-height, scrollable, read-only text view for the force-re-init
    /// file list. Caps the alert's vertical growth so the action buttons stay
    /// visible no matter how many files would be overwritten — the list
    /// scrolls within this 200pt-tall box instead of expanding the alert.
    private static func scrollableFileList(_ text: String) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false

        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.string = text
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true

        scroll.documentView = textView
        return scroll
    }
}

extension RootProject {
    var badgeLetter: String {
        let trimmed = displayTitle.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    /// Stable accent colour derived from the project id so the badges
    /// don't all collapse to the same hue.
    var badgeColor: Color {
        let palette: [Color] = [
            Color(red: 0.65, green: 0.20, blue: 0.20),
            Color(red: 0.20, green: 0.45, blue: 0.70),
            Color(red: 0.20, green: 0.55, blue: 0.35),
            Color(red: 0.60, green: 0.45, blue: 0.10),
            Color(red: 0.45, green: 0.25, blue: 0.60),
            Color(red: 0.20, green: 0.50, blue: 0.55),
            Color(red: 0.55, green: 0.30, blue: 0.45),
        ]
        let bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
        let index = Int(bytes.first ?? 0) % palette.count
        return palette[index]
    }

    /// `cwd` with the home directory shown as `~`.
    var displayCwd: String {
        let home = NSHomeDirectory()
        if cwd == home { return "~" }
        if cwd.hasPrefix(home + "/") { return "~" + cwd.dropFirst(home.count) }
        return cwd
    }
}
