import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// The project's DB agent beside the Databases page, so you can talk to it
/// while looking at the console, tables and findings. This panel is the
/// only place it shows: the workspace hides it (`isLibraryAgent`), and the
/// terminal is resumed here (`resumeIfPaused`), never through
/// `selectSidebar`, which would select it. Width and open state live on `DatabaseWorkspace` (per
/// project). The session owns its terminal view; this only reparents it.
struct DBAgentPanel: View {
    @ObservedObject var root: RootProject
    @ObservedObject var workspace: DatabaseWorkspace
    let isVisible: Bool
    @EnvironmentObject private var store: DatabaseExplorerStore
    /// The width while a drag runs; committed on release.
    @State private var dragWidth: Double?

    static let minWidth: Double = 320
    static let maxFraction: Double = 0.7

    /// The Databases page's width, to keep the page usable beside it.
    let totalWidth: CGFloat

    var body: some View {
        let width = clamped(dragWidth ?? workspace.agentPanelWidth)
        HStack(spacing: 0) {
            PanelResizeHandle(
                onDrag: { dx in dragWidth = clamped((dragWidth ?? workspace.agentPanelWidth) - dx) },
                onEnd: {
                    if let dragWidth { workspace.agentPanelWidth = dragWidth }
                    dragWidth = nil
                })
            content
                .frame(width: width)
        }
    }

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 0) {
            if let session = DatabaseWiring.existingAgent(in: root.children) {
                DBAgentTerminal(session: session, isVisible: isVisible, onHide: { workspace.agentPanelOpen = false })
            } else {
                DBAgentPanelHeader(title: "DB agent", onHide: { workspace.agentPanelOpen = false })
                Divider()
                VStack(spacing: AppShellTokens.paddingM) {
                    Image(systemName: "sparkles").scaledFont(.system(size: 24)).foregroundStyle(AppShellTokens.secondaryInk)
                    Text("The DB agent isn't running").scaledFont(.system(size: 12.5, weight: .semibold))
                    Button("Start DB Agent") { store.openDBAgent?(root.id) }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    private func clamped(_ width: Double) -> Double {
        let hi = max(Self.minWidth, Double(totalWidth) * Self.maxFraction)
        return min(max(width, Self.minWidth), hi)
    }
}

/// The agent's terminal under the panel header. A paused agent (after a
/// relaunch) is resumed from `.task` once the panel shows.
private struct DBAgentTerminal: View {
    @ObservedObject var session: TerminalSession
    let isVisible: Bool
    let onHide: () -> Void
    @EnvironmentObject private var terminals: TerminalStore

    private var isPaused: Bool { session.view == nil && !session.isRunning && !session.isExternal }

    var body: some View {
        VStack(spacing: 0) {
            DBAgentPanelHeader(title: session.displayTitle, onHide: onHide)
            Divider()
            if session.isExternal {
                Text("Running in an external terminal")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isPaused {
                VStack(spacing: AppShellTokens.paddingM) {
                    ProgressView().controlSize(.small)
                    Text("Resuming the DB agent…").scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TerminalContainer(session: session, isVisible: isVisible)
                    .terminalSheet()
            }
        }
        .task(id: isVisible) {
            guard isVisible, isPaused else { return }
            terminals.resumeIfPaused(session)
        }
    }
}

private struct DBAgentPanelHeader: View {
    let title: String
    let onHide: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").scaledFont(.system(size: 11)).foregroundStyle(DatabasesStyle.link)
            Text(title).scaledFont(.system(size: 12, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
            IconButton(symbol: "xmark", help: "Hide the panel (the agent keeps running)", action: onHide)
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(AppShellTokens.sidebarBackground, in: Rectangle())
    }
}

/// The panel's left edge: drag to resize. Reports horizontal movement
/// since the last event.
private struct PanelResizeHandle: View {
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    @State private var hovering = false
    @State private var last: CGFloat?

    var body: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(hovering ? 0.6 : 0.25)).frame(width: 1)
        }
        .frame(width: 6)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let x = value.location.x
                    onDrag(x - (last ?? value.startLocation.x))
                    last = x
                }
                .onEnded { _ in
                    last = nil
                    onEnd()
                }
        )
    }
}
