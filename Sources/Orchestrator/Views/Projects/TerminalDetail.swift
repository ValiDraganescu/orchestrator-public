import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Terminal detail pane, headerless: the sidebar's selected row already
/// names the terminal. Mounts a real PTY via the same
/// `HostingView` reparenting pattern as the prior `TerminalDetail` — never
/// recreate the terminal view; only reparent.
///
/// First-mount flow when `session.view == nil` (paused after rehydrate
/// or freshly added before `wireAndResume` populated `view`):
///   body reads `session.view` → nil → schedules a deferred
///   `store.selectedSession()` via `Task { @MainActor in ... }` so the
///   resume call never happens inside a render pass (CLAUDE.md
///   "Render-cycle safety"). The store's `selectedSession()` itself
///   also defers via `Task { @MainActor in self.wireAndResume(s) }` —
///   redundant but cheap. Once `isRunning` flips to `true`, the
///   `@ObservedObject` triggers a re-render and `TerminalContainer`
///   sees the populated view, reparenting it into `HostingView`.
struct TerminalDetail: View {
    @ObservedObject var session: TerminalSession
    /// The picked checkout's file tree: its open file opens on this
    /// terminal's sheet, left of the terminal (`OpenFileSplit`).
    var openFiles: FileTreeModel? = nil
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var state: AppState

    var body: some View {
        ZStack {
            if session.isExternal {
                // Externally-hosted (IDE-adopted) session: the PTY lives
                // in another app — nothing to mount here.
                VStack(spacing: AppShellTokens.paddingM) {
                    Image(systemName: "rectangle.connected.to.line.below")
                        .scaledFont(.system(size: 28, weight: .regular))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Text("Running in an external terminal")
                        .scaledFont(.system(size: 13, weight: .semibold))
                    Text("This team member was adopted from another app (e.g. an IDE terminal tab). Its output lives there; it is still reachable on the channel and can be closed from the sidebar.")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
            } else {
                // The sheet runs under the floating session tabs and dock;
                // the terminal and Up next are padded clear of them, so the
                // prompt and the last lines are never under a bar. It is
                // inset from the window on every edge, the top included, so
                // its top lines up with the sidebar's (the system insets
                // the glass sidebar by the same amount).
                UnderFloatingBars { bars in
                    let inset = AppShellTokens.paddingM
                    // The top inset comes out of the bars' clearance, so
                    // the terminal keeps its place and size.
                    let clearing = EdgeInsets(top: max(0, bars.top - inset), leading: bars.leading,
                                              bottom: bars.bottom, trailing: bars.trailing)
                    let terminal = VStack(spacing: AppShellTokens.paddingM) {
                        TerminalContainer(session: session, isVisible: state.currentTab == .projects)
                        if session.isClaudeTerminal {
                            PromptQueuePanel(session: session)
                        }
                    }
                    .terminalSheetInsets(clearing: clearing)
                    // The ribbon (and an agent's tool windows) at its right,
                    // on the same sheet and under the one session tab bar
                    // (`ToolWindows/CLAUDE.md`).
                    // The open file opens on the same sheet, left of the
                    // terminal, so the sheet and the bars never move.
                    ToolWindowArea(agent: session.isClaudeTerminal ? session : nil, clearing: clearing) {
                        OpenFileSplit(tree: openFiles, clearing: clearing, onSheet: true) { terminal }
                    }
                    .terminalSheetGround()
                    .padding(inset)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { ensureResumed() }
        .onChange(of: session.id) { _, _ in ensureResumed() }
    }

    /// Trigger resume off the body. `selectedID` writes drive
    /// `TerminalStore.selectedSession()` which already schedules
    /// `wireAndResume` on the next runloop tick — we just need to make
    /// sure the store knows which session is selected.
    private func ensureResumed() {
        guard !session.isRunning else { return }
        Task { @MainActor in
            store.selectSidebar(.session(session.id))
            _ = store.selectedSession()
        }
    }
}

// MARK: - Terminal sheet

extension View {
    /// A terminal on its rounded sheet: the terminal's own ground
    /// (`TerminalPalette.background`, light or dark with the window),
    /// with the text inset from the rounded corners. Content, not glass.
    /// `clearing` adds the floating bars' insets inside the sheet, so the
    /// sheet runs under them while the terminal stays clear.
    func terminalSheet(clearing bars: EdgeInsets = EdgeInsets()) -> some View {
        terminalSheetInsets(clearing: bars).terminalSheetGround()
    }

    /// The terminal's insets inside its sheet (from the rounded corners and
    /// the floating bars), without the sheet: for a sheet that holds more
    /// than the terminal (an agent's tool windows).
    func terminalSheetInsets(clearing bars: EdgeInsets = EdgeInsets()) -> some View {
        padding(.vertical, 10)
            .padding(.horizontal, AppShellTokens.sheetContentInset)
            .padding(bars)
    }

    /// The terminal's rounded sheet alone.
    func terminalSheetGround() -> some View {
        background(
            Color(nsColor: TerminalPalette.background),
            in: RoundedRectangle(cornerRadius: AppShellTokens.radiusSheet, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusSheet, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}

// MARK: - TerminalContainer

/// Provides `TerminalContainer`. Same `HostingView` reparenting
/// invariant: the session permanently owns its `TerminalHostView`; the
/// hosting view's job is to reparent it as needed. SwiftUI may recreate
/// the representable freely — never recreate the terminal view itself.
struct TerminalContainer: NSViewRepresentable {
    let session: TerminalSession?
    let viewToken: ObjectIdentifier?
    /// False while the hosting tab is hidden (every tab stays mounted in
    /// the window's ZStack at opacity 0). Hides the `HostingView`, so a
    /// hidden terminal neither redraws on PTY output, keeps keyboard
    /// focus, nor swallows drops (`TerminalHostView.acceptsDrops`).
    let isVisible: Bool

    init(session: TerminalSession?, isVisible: Bool = true) {
        self.session = session
        self.viewToken = session?.view.map(ObjectIdentifier.init)
        self.isVisible = isVisible
    }

    func makeNSView(context: Context) -> HostingView {
        let host = HostingView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        host.setSession(session, visible: isVisible)
        host.setVisible(isVisible)
        session?.view?.acceptsDrops = isVisible
        return host
    }

    func updateNSView(_ nsView: HostingView, context: Context) {
        nsView.setSession(session, visible: isVisible)
        nsView.setVisible(isVisible)
        session?.view?.acceptsDrops = isVisible
    }
}

final class HostingView: NSView {
    private weak var currentSession: TerminalSession?
    private weak var installedTerminal: TerminalHostView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Clip the hosted terminal to our bounds. NSView does NOT clip
        // subviews by default, so a SwiftTerm view sized even 1pt
        // taller than `bounds` (autoresizing rounding, a transient
        // layout pass) would bleed past the bottom edge and shadow
        // the `DragHandle` strip directly below us — AppKit hit-tests
        // the NSView subtree before SwiftUI sees the gesture, so the
        // resize handle would silently stop receiving drags.
        clipsToBounds = true
        // Clear: the terminal fills these bounds and paints its own
        // ground; the rounded sheet behind it is `terminalSheet()`.
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        clipsToBounds = true
    }

    /// One terminal can have two containers: an agent shown in its own tab
    /// (a video's, a PR reviewer) and as a tab of its project. The one that
    /// shows takes it; a hidden one never takes it from another, and takes
    /// it back when it shows again (it was left blank after a trip to
    /// Projects).
    func setSession(_ session: TerminalSession?, visible: Bool) {
        let desired = session?.view
        let elsewhere = desired.map { $0.superview != nil && $0.superview !== self } ?? false
        if session?.id == currentSession?.id && desired === installedTerminal && (!elsewhere || !visible) { return }
        if elsewhere && !visible {
            for sub in subviews where sub !== desired { sub.removeFromSuperview() }
            currentSession = session
            installedTerminal = desired
            return
        }
        for sub in subviews { sub.removeFromSuperview() }
        currentSession = session
        installedTerminal = desired
        guard let terminal = desired else { return }
        // Do NOT size the terminal here. A freshly made HostingView still
        // has the 800×500 placeholder frame from `makeNSView`, and every
        // frame change reaches SwiftTerm's `setFrameSize` → new PTY winsize
        // → SIGWINCH → the running TUI repaints and the buffer rewraps.
        // Bouncing a live terminal through the placeholder size (and back)
        // on reattach is what scrambled scrollback when switching projects.
        // `layout()` syncs the frame once — with the real, SwiftUI-assigned
        // bounds — and only when the size actually changed.
        terminal.autoresizingMask = []
        addSubview(terminal)
        needsLayout = true
        DispatchQueue.main.async { [weak self] in
            // `wantsVisible`: a hide may still be on its way (`setVisible`).
            guard let self, self.wantsVisible, !self.isHidden else { return }
            self.window?.makeFirstResponder(terminal)
        }
    }

    /// Whether the terminal had focus when its tab was hidden — it gets
    /// it back when the tab shows again.
    private var refocusOnShow = false

    /// Hidden views skip display entirely: a streaming agent in a hidden
    /// tab stops costing main-thread draws. Hiding a first responder also
    /// hands focus away, so keystrokes can't land in an invisible terminal.
    func setVisible(_ visible: Bool) {
        wantsVisible = visible
        guard isHidden == visible else { return }
        if visible {
            isHidden = false
            guard let terminal = installedTerminal else { return }
            terminal.needsDisplay = true
            if refocusOnShow {
                refocusOnShow = false
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isHidden, self.installedTerminal === terminal else { return }
                    self.window?.makeFirstResponder(terminal)
                }
            }
        } else {
            // Hiding the first responder makes AppKit walk the key-view
            // loop, which asks SwiftUI for its focusable views. Done inside
            // SwiftUI's update (this runs from `updateNSView`) that query
            // re-entered the graph: AttributeGraph reported a cycle without
            // end and the Lab hung at 100% CPU (2026-12-18, Video's "Show
            // the Agent in Projects"). So the hide waits for the update to end.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.wantsVisible, !self.isHidden else { return }
                self.refocusOnShow = self.installedTerminal.map { self.window?.firstResponder === $0 } ?? false
                self.isHidden = true
            }
        }
    }

    /// The last `setVisible`: a hide waits a turn of the run loop, and is
    /// dropped when the container was shown again meanwhile.
    private var wantsVisible = true

    override func layout() {
        super.layout()
        // Skip degenerate bounds (transient teardown/first-pass sizes) so a
        // detached-in-progress host never shrinks the PTY.
        guard let terminal = installedTerminal, bounds.width > 1, bounds.height > 1 else { return }
        if terminal.frame != bounds { terminal.frame = bounds }
    }
}
