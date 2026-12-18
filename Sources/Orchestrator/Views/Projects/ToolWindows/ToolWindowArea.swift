import AppKit
import OrchestratorCore
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI

/// The selection (a terminal, a run, the empty checkout) with the ribbon at
/// its right and the open tool window between them, as in JetBrains IDEs.
/// Every ribbon icon opens here: the agent's Issues, the project's pages, the
/// treemap. Beside a terminal it is all on the terminal's one rounded sheet
/// (`TerminalDetail` paints it around this view, `onSheet`), under the one
/// session tab bar: agents on the left of the bar, Terminals / Runs
/// right-aligned over the tool windows. Anywhere else the panel is a content
/// sheet of its own.
///
///   ╭──────────────────────────────────────────────╮
///   │ + agent tabs              Terminals  Runs    │  ← session tab bar
///   │ terminal                 │ Issues       │ ▣ │
///   │                          │              │ ▣ │
///   ╰──────────────────────────────────────────────╯
///                       divider/grip  panel   ribbon
///
/// The ribbon always shows; clicking an icon opens its panel, clicking it
/// again collapses it to the ribbon. The divider on the panel's left edge is
/// the grip: drag to resize, committed on release. Nothing sits over the
/// terminal: a SwiftUI view over its `NSView` loses hit-testing to it.
struct ToolWindowArea<Content: View>: View {
    /// The agent whose Issues open here; nil (a shell, a run, the empty
    /// checkout) = no Issues.
    let agent: TerminalSession?
    /// The floating bars' clearance (the session tab bar, the dock): the
    /// tool windows start below the one tab bar and end above the dock.
    var clearing = EdgeInsets()
    /// On the terminal's sheet; false = the panel gets a sheet of its own.
    var onSheet = true
    @ViewBuilder let content: () -> Content

    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var trees: ProjectTreeStore
    @State private var areaWidth: CGFloat = 0
    /// The width while the grip is dragged; nil = the saved one.
    @State private var dragWidth: CGFloat?
    @State private var dragStart: CGFloat = 0
    /// Bumped when a saved width changes outside a drag (reset), so the
    /// body reads it again.
    @State private var widthEpoch = 0

    private static var ribbonWidth: CGFloat { 36 }
    /// The selection keeps at least this much while a panel is open.
    private static var contentMinWidth: CGFloat { 260 }
    private static var gripWidth: CGFloat { 9 }
    /// The terminal's own top / bottom inset in the sheet (`terminalSheetInsets`).
    private static var verticalInset: CGFloat { 10 }

    /// The open window, when it can show here (Issues needs an agent, the
    /// docs a git project, the Project tree its module).
    private var open: ToolWindow? {
        guard let window = state.openToolWindow, let root = state.currentRoot else { return nil }
        return ToolWindowAvailability.shows(window, root: root, hasAgent: agent != nil, trees: trees) ? window : nil
    }

    var body: some View {
        HStack(spacing: 0) {
            content()
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            if let open, let root = state.currentRoot {
                PanelGrip(
                    onBegin: { dragStart = panelWidth(open) },
                    onDrag: { dx in dragWidth = clamped(dragStart - dx) },
                    onEnd: {
                        if let dragWidth { UserDefaults.standard.set(Double(dragWidth), forKey: ToolWindow.widthKey) }
                        dragWidth = nil
                    },
                    onReset: {
                        UserDefaults.standard.removeObject(forKey: ToolWindow.widthKey)
                        widthEpoch += 1
                    }
                )
                .frame(width: Self.gripWidth)
                .padding(.top, clearing.top + Self.verticalInset)
                .padding(.bottom, clearing.bottom + Self.verticalInset)
                // A page wider than the panel (Security's fixed columns) is
                // cut at the panel's right edge, never drawn over the terminal.
                panelSurface(
                    panel(open, root: root)
                        .frame(width: dragWidth ?? panelWidth(open), alignment: .topLeading)
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                        .clipped()
                )
                .padding(.top, clearing.top + Self.verticalInset)
                .padding(.bottom, clearing.bottom + Self.verticalInset)
                .id(open)
                .background { Color.clear.id(widthEpoch) }
            }
            ToolWindowRibbon(agent: agent, openRaw: Binding(
                get: { state.openToolWindow?.rawValue ?? "" },
                set: { state.openToolWindow = ToolWindow(rawValue: $0) }))
                .padding(.top, clearing.top + Self.verticalInset)
                .padding(.bottom, clearing.bottom + Self.verticalInset)
                .frame(width: Self.ribbonWidth)
                .padding(.leading, onSheet ? 0 : AppShellTokens.paddingS)
                .padding(.trailing, AppShellTokens.paddingS)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        // The pane's width, never the content's (see FilesTerminalSplit).
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { areaWidth = $0 }
    }

    @ViewBuilder
    private func panelSurface<Panel: View>(_ panel: Panel) -> some View {
        if onSheet {
            panel
        } else {
            panel.contentSheet()
        }
    }

    @ViewBuilder
    private func panel(_ window: ToolWindow, root: RootProject) -> some View {
        switch window {
        case .issues:
            if let agent { TrackedIssuesPanel(session: agent) }
        case .artifacts:
            ArtifactsPanel(root: root)
        case .treemap:
            // Leading: a page wider than the panel must not push the
            // header (centred in the wider stack) out of sight.
            VStack(alignment: .leading, spacing: 0) {
                ToolWindowHeader(window: window)
                ProjectTreemapPane(root: root)
            }
        default:
            if let item = window.libraryItem(projectPath: root.cwd) {
                VStack(alignment: .leading, spacing: 0) {
                    ToolWindowHeader(window: window, subtitle: window.isDocs ? "Drag a row to a terminal" : "")
                    LibraryDetailRouter(selection: item, root: root)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func panelWidth(_ window: ToolWindow) -> CGFloat {
        let saved = ToolWindow.savedWidth
        return clamped(CGFloat(saved))
    }

    /// Keeps the selection usable; a narrow pane gives the panel its minimum.
    private func clamped(_ width: CGFloat) -> CGFloat {
        guard areaWidth > 0 else { return max(width, ToolWindow.minWidth) }
        let most = areaWidth - Self.ribbonWidth - AppShellTokens.paddingS - Self.gripWidth - Self.contentMinWidth
        return min(max(width, ToolWindow.minWidth), max(ToolWindow.minWidth, most)).rounded()
    }
}

/// The panel's left edge, a divider line on the sheet: drag to resize,
/// double-click for the default width.
private struct PanelGrip: View {
    let onBegin: () -> Void
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    let onReset: () -> Void
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        Rectangle()
            .fill(hovering || dragging ? Color.secondary.opacity(0.45) : Color.primary.opacity(0.1))
            .frame(width: 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if !dragging { dragging = true; onBegin() }
                        onDrag(value.translation.width)
                    }
                    .onEnded { _ in
                        dragging = false
                        onEnd()
                    }
            )
            .onTapGesture(count: 2, perform: onReset)
            .help("Drag to resize, double-click for the default width")
    }
}
