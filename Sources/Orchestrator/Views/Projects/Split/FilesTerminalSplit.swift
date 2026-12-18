import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore
import OrchestratorSyntax

/// The selection while a file is open: the file on the left, the selection
/// (terminal, agent, run, empty checkout) on the right. It sits inside the
/// selection's place, under the one session tab bar and left of the tool
/// windows, so opening a file never moves the bar, the ribbon or the
/// terminal's sheet: beside a terminal it is on the terminal's rounded
/// sheet (`onSheet`), which runs under the floating bars as it does alone.
///
///   ╭──────────────────────────────────────────────────╮
///   │ + agent tabs                  Terminals  Runs    │  ← session tab bar
///   │ ╭FileViewer────╮‹›terminal        │ Issues  │ ▣ │
///   │ ╰──────────────╯                  │         │ ▣ │
///   ╰──────────────────────────────────────────────────╯
///
/// Either side folds into a rail on its edge and the other fills the pane
/// (animated: the file viewer slides and resizes, the terminal only slides);
/// `ProjectNavigation.collapsedPane` is one value, so only one side is ever
/// folded. The split and the fold are per project (`AppState`'s
/// navigation accessors), persisted.
struct FilesTerminalSplit<Left: View, Selection: View>: View {
    /// What the left side shows, for the folded rail's tooltip ("Show <name>").
    let leftName: String
    /// The left side; its argument is whether Esc should close it (only while the terminal is
    /// folded: next to a visible terminal Esc is Claude's interrupt).
    @ViewBuilder let left: (_ closesOnEscape: Bool) -> Left
    /// The floating bars' clearance (the session tab bar, the dock) when
    /// the split runs under them, on the terminal's sheet; zero below them.
    var clearing = EdgeInsets()
    /// On the terminal's sheet: the file viewer is a card inset like the
    /// terminal's text; false = a sheet of its own, inset from the pane.
    var onSheet = false
    @ViewBuilder let selection: () -> Selection
    @EnvironmentObject private var state: AppState

    @State private var width: CGFloat = 0
    /// The fraction while a divider drag runs; committed on release, so a
    /// drag doesn't publish (and save) the navigation every frame.
    @State private var dragFraction: Double?
    /// The fold before the current one, read while a fold animates.
    @State private var previousCollapsed: ContentPane?
    /// The fold on screen while it isn't saved yet (`.some(nil)` = both
    /// sides showing); nil = show the saved one.
    @State private var pendingFold: ContentPane??
    @State private var commit: Task<Void, Never>?

    private static var filesMinWidth: CGFloat { 220 }
    private static var selectionMinWidth: CGFloat { 300 }
    private static var space: String { "FilesTerminalSplit" }

    /// The fold shown: the one in flight, else the project's saved one.
    private var collapsed: ContentPane? {
        pendingFold ?? state.collapsedContentPane
    }

    var body: some View {
        let collapsed = self.collapsed
        HStack(spacing: 0) {
            if collapsed == .files {
                CollapsedPaneRail(pane: .files, help: "Show \(leftName) (\u{2325}\u{2318}[)") {
                    state.toggleContentPane(.files)
                }
                .padding(.top, clearing.top)
                .padding(.bottom, clearing.bottom)
                .transition(.opacity)
            } else {
                left(collapsed == .terminal)
                    .contentSheet()
                    .padding(leftInsets)
                    .frame(width: collapsed == nil ? filesWidth : nil)
                    .frame(maxWidth: collapsed == .terminal ? .infinity : nil, maxHeight: .infinity)
                    // Slides out over the terminal, which already took its room.
                    .transition(.move(edge: .leading))
                    .zIndex(1)
            }
            if collapsed == nil {
                SplitDivider(
                    space: Self.space,
                    onDrag: { x in dragFraction = clamped(Double(x / max(width, 1))) },
                    onDragEnd: {
                        if let dragFraction { state.filesPaneFraction = dragFraction }
                        dragFraction = nil
                    },
                    onReset: { state.filesPaneFraction = nil },
                    onCollapse: { state.toggleContentPane($0) }
                )
                .padding(.top, clearing.top)
                .padding(.bottom, clearing.bottom)
                .transition(.opacity)
                .zIndex(2)
            }
            if collapsed == .terminal {
                CollapsedPaneRail(pane: .terminal, help: "Show the terminal (\u{2325}\u{2318}])") {
                    state.toggleContentPane(.terminal)
                }
                .padding(.top, clearing.top)
                .padding(.bottom, clearing.bottom)
                .transition(.opacity)
            } else {
                selection()
                    // minWidth 0: the selection gets what is left and can never
                    // widen the split past its pane (a tool window with a wide
                    // minimum would, and the measured width below would follow it).
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.move(edge: .trailing))
                    // Every width change resizes the PTY and makes the
                    // program in it redraw, so the terminal is never
                    // resized frame by frame: when the file viewer folds or
                    // unfolds it takes its new width at once (under the
                    // sliding file viewer); when it folds or unfolds itself
                    // it only slides.
                    .transaction(value: collapsed) { t in
                        if foldMovesOnlyTheFileViewer(to: collapsed) { t.animation = nil }
                    }
            }
        }
        // The pane's width, never the content's: a frame with both bounds takes the
        // width it is offered. Measuring the HStack itself let a side wider than its
        // share widen `width`, hence `filesWidth`, hence the HStack, without end
        // (the main thread laid out the window forever: Features beside Security).
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .clipped()
        .animation(Self.foldAnimation, value: collapsed)
        .coordinateSpace(name: Self.space)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: collapsed) { _, now in previousCollapsed = now }
        .onAppear {
            previousCollapsed = collapsed
            state.foldHandler = { fold($0) }
        }
        .onDisappear {
            state.foldHandler = nil
            if let pendingFold {
                commit?.cancel()
                state.collapsedContentPane = pendingFold
            }
        }
    }

    /// Folds `pane` (or unfolds it when it is the folded one) on screen at
    /// once, and saves it to the project once the animation is over.
    private func fold(_ pane: ContentPane) {
        let next: ContentPane? = collapsed == pane ? nil : pane
        withAnimation(Self.foldAnimation) { pendingFold = .some(next) }
        commit?.cancel()
        commit = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            state.collapsedContentPane = next
            pendingFold = nil
        }
    }

    private static var foldAnimation: Animation { .smooth(duration: 0.22) }

    /// The file viewer's card inside the split: on the terminal's sheet it
    /// keeps as far from the floating bars and the sheet's edges as the
    /// terminal's text (`terminalSheetInsets`); a sheet of its own is inset
    /// from the pane.
    private var leftInsets: EdgeInsets {
        if onSheet {
            let inset: CGFloat = 10
            return EdgeInsets(top: clearing.top + inset, leading: inset,
                              bottom: clearing.bottom + inset, trailing: 0)
        }
        let inset = AppShellTokens.paddingM
        return EdgeInsets(top: inset, leading: inset, bottom: inset, trailing: 0)
    }

    /// The fold in flight involves the file viewer only: the terminal stays
    /// on screen and just changes width.
    private func foldMovesOnlyTheFileViewer(to now: ContentPane?) -> Bool {
        now != .terminal && previousCollapsed != .terminal
    }

    private var filesWidth: CGFloat {
        CGFloat(clamped(dragFraction ?? state.filesPaneFraction ?? 0.5)) * width
    }

    /// Keeps both sides usable; a pane too narrow for both minimums splits
    /// in half.
    private func clamped(_ fraction: Double) -> Double {
        guard width > 0 else { return fraction }
        let lo = Double(Self.filesMinWidth / width)
        let hi = 1 - Double(Self.selectionMinWidth / width)
        guard lo < hi else { return 0.5 }
        return min(max(fraction, lo), hi)
    }
}

/// The draggable line between the two sides, with a fold button for each:
/// ‹ folds the file viewer, › folds the terminal. Double-click splits in
/// half. Its buttons live inside its own frame: a SwiftUI overlay on the
/// terminal's `NSView` would lose hit-testing to it.
private struct SplitDivider: View {
    let space: String
    let onDrag: (CGFloat) -> Void
    let onDragEnd: () -> Void
    let onReset: () -> Void
    let onCollapse: (ContentPane) -> Void
    @State private var hovering = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.secondary.opacity(hovering ? 0.45 : 0))
                .frame(width: 1)
            VStack(spacing: 2) {
                foldButton(.files, symbol: "chevron.left", help: "Collapse the file viewer (\u{2325}\u{2318}[)")
                foldButton(.terminal, symbol: "chevron.right", help: "Collapse the terminal (\u{2325}\u{2318}])")
            }
            .padding(.vertical, 4)
            // A small floating control between the sheets: glass.
            .glassCapsule()
        }
        .frame(width: 14)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(space))
                .onChanged { onDrag($0.location.x) }
                .onEnded { _ in onDragEnd() }
        )
        .onTapGesture(count: 2, perform: onReset)
        .help("Drag to resize, double-click to split in half")
    }

    private func foldButton(_ pane: ContentPane, symbol: String, help: String) -> some View {
        Button { onCollapse(pane) } label: {
            Image(systemName: symbol)
                .scaledFont(.system(size: 9, weight: .bold))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: 14, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// A folded side: a thin rail on its edge. Clicking anywhere on it unfolds.
private struct CollapsedPaneRail: View {
    let pane: ContentPane
    let help: String
    let onExpand: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onExpand) {
            VStack(spacing: AppShellTokens.paddingM) {
                Image(systemName: pane == .files ? "chevron.right" : "chevron.left")
                    .scaledFont(.system(size: 10, weight: .bold))
                Image(systemName: pane == .files ? "doc.text" : "terminal")
                    .scaledFont(.system(size: 13))
                Spacer()
            }
            .foregroundStyle(hovering ? .primary : .secondary)
            .padding(.top, AppShellTokens.paddingL)
            .frame(width: 28)
            .frame(maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.08 : 0.04))
                    .padding(.vertical, AppShellTokens.paddingM)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// View → fold / unfold either side of the current project's split
/// (⌥⌘[ the file viewer, ⌥⌘] the terminal).
struct ContentPaneMenuItems: View {
    @ObservedObject var state: AppState

    var body: some View {
        let collapsed = state.collapsedContentPane
        Button(collapsed == .files ? "Show File Viewer" : "Collapse File Viewer") {
            state.toggleContentPane(.files)
        }
        .keyboardShortcut("[", modifiers: [.option, .command])
        .disabled(state.currentTab != .projects)
        Button(collapsed == .terminal ? "Show Terminal" : "Collapse Terminal") {
            state.toggleContentPane(.terminal)
        }
        .keyboardShortcut("]", modifiers: [.option, .command])
        .disabled(state.currentTab != .projects)
    }
}
