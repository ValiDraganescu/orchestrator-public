import Foundation

/// Answers one of Claude Code's two-option startup dialogs by choosing the
/// option the startup chain wants, wherever the highlight starts: the
/// folder-trust dialog ("Yes, I trust this folder") and Code Mode's
/// first-launch confirmation ("Yes, turn on Code Mode").
///
/// Claude Code puts the cautious option first and highlights it (2.1.325
/// and 2.1.327: `❯ No, exit`, `❯ No, start without it`), and Enter there
/// quits claude or starts it without Code Mode. So the answer reads which
/// option the `❯` marks, presses Down while it marks the other one, and
/// presses Enter only once a repaint shows it on the wanted one. A layout
/// that highlights the wanted option first gets Enter straight away.
///
/// Keys go on a tick (`firstDelay`, then `retryInterval`), never in the
/// burst that paints the dialog: Claude Code paints the options without
/// the `❯`, queries the terminal (`ESC[?u`, `ESC]…;?`, `ESC[c`), then
/// paints the `❯`, and a key sent during the queries is dropped (an
/// app-spawned agent sat on the trust dialog, 2026-11-18). A Down that was
/// dropped (no repaint) is sent again. There is no Enter retry: a second
/// Enter could land in the next dialog.
///
/// Needles are matched like the rest of the startup chain, against the
/// ANSI-stripped output without spaces (`ExpectationRegistry`), and include
/// the `❯`, so the first paint (no marker yet) matches nothing. After an
/// arrow key Claude Code repaints only the option lines, e.g.
/// `No,exit⏎❯Yes,Itrustthisfolder`. Captured bytes:
/// `Tests/OrchestratorCoreTests/Fixtures/{TrustDialog,CodeModeDialog}`.
final class ClaudeChoiceDialog {
    struct Dialog {
        /// For the log: "trust dialog: answered Yes after 1 Down(s)".
        let name: String
        /// The `❯` on the option to choose.
        let wanted: [String]
        /// The `❯` on the other option.
        let other: [String]

        /// The folder-trust dialog (first launch in a folder Claude hasn't
        /// trusted). The numbered forms are the older layout; "continue without
        /// these permissions" is Claude Code's other cancel label. Not a bare
        /// `❯No,`: Code Mode's dialog highlights "No, start without it".
        static let trust = Dialog(
            name: "trust dialog",
            wanted: ["❯Yes,Itrustthisfolder", "❯1.Yes,Itrustthisfolder"],
            other: ["❯No,exit", "❯No,continuewithoutthesepermissions",
                    "❯2.No,exit", "❯2.No,continuewithoutthesepermissions"])

        /// Code Mode's confirmation (first Code Mode launch per Claude config
        /// dir). After Enter on "Yes" Claude Code restarts itself and shows the
        /// rest of the chain.
        static let codeMode = Dialog(
            name: "Code Mode dialog",
            wanted: ["❯Yes,turnonCodeMode"],
            other: ["❯No,startwithoutit"])
    }

    static let firstDelay: TimeInterval = 0.3
    static let retryInterval: TimeInterval = 0.7
    /// Downs sent before giving up (the 15 s ready fallback still fires).
    static let maxDowns = 8

    private enum Highlight { case wanted, other }

    let dialog: Dialog
    /// Needles on its output, keys into its PTY.
    private weak var view: TerminalHostView?

    private var tokens: [ExpectationToken] = []
    private var highlight: Highlight?
    private var tickPending = false
    private var downs = 0
    private var disarmed = false

    init(_ dialog: Dialog, view: TerminalHostView) {
        self.dialog = dialog
        self.view = view
    }

    /// Arm the needles. The dialog may never come (a trusted folder, Code
    /// Mode already confirmed).
    func arm() {
        for needle in dialog.wanted {
            if let token = view?.expect(text: needle, then: { [weak self] in self?.saw(.wanted) ?? .done }) { tokens.append(token) }
        }
        for needle in dialog.other {
            if let token = view?.expect(text: needle, then: { [weak self] in self?.saw(.other) ?? .done }) { tokens.append(token) }
        }
    }

    /// Stop answering: the dialog is answered, never came (Claude is past
    /// it), or the terminal went away. A pending tick then sends nothing.
    func disarm() {
        disarmed = true
        for token in tokens { view?.cancelExpect(token) }
        tokens.removeAll()
    }

    private func saw(_ painted: Highlight) -> ExpectationResult {
        guard !disarmed else { return .done }
        highlight = painted
        // The first sighting waits out Claude Code's terminal queries; after
        // a Down the pending retry tick reads the repaint.
        tick(after: Self.firstDelay)
        return .continue
    }

    private func tick(after delay: TimeInterval) {
        guard !tickPending else { return }
        tickPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.act() }
    }

    private func act() {
        tickPending = false
        guard !disarmed else { return }
        switch highlight {
        case .wanted:
            view?.send(txt: "\r")
            Log.info("\(dialog.name): answered Yes after \(downs) Down(s)")
            disarm()
        case .other:
            guard downs < Self.maxDowns else {
                Log.info("\(dialog.name): \"Yes\" never highlighted after \(downs) Downs; leaving it")
                disarm()
                return
            }
            view?.send(txt: ClaudeTerminal.arrowDown)
            downs += 1
            tick(after: Self.retryInterval)
        case nil:
            break
        }
    }
}
