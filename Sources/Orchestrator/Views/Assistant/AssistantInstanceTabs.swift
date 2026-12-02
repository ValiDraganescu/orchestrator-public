import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The Assistant header's instance tabs: one capsule per assistant (status
/// dot + name, × on hover), the open one lifted, and "+" for a new one.
/// Every instance shares the assistant home; each is its own conversation.
/// Names follow Claude's `/rename`, or Rename… in the tab's context menu.
struct AssistantInstanceTabs: View {
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject var root: RootProject

    var body: some View {
        HStack(spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(root.children) { session in
                        AssistantInstanceTab(
                            session: session,
                            isSelected: store.selectedAssistant?.id == session.id,
                            select: { Self.show(session, store: store) },
                            close: { store.closeAssistant(session) }
                        )
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Button {
                Self.show(store.newAssistantSession(), store: store)
            } label: {
                Image(systemName: "plus")
                    .scaledFont(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("New assistant: another conversation in the same home (persona, memory, skills)")
        }
        .padding(3)
        .glassCapsule()
    }

    /// Select, then hand the keyboard to its terminal once it is installed.
    static func show(_ session: TerminalSession, store: TerminalStore) {
        store.selectAssistant(session)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard let view = session.view, let window = view.window else { return }
            window.makeFirstResponder(view)
        }
    }
}

private struct AssistantInstanceTab: View {
    @ObservedObject var session: TerminalSession
    let isSelected: Bool
    let select: () -> Void
    let close: () -> Void

    @State private var hovering = false
    @State private var renaming = false
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(session.isRunning ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 6, height: 6)
                .help(session.isRunning ? "Running" : "Paused")
            Text(session.displayTitle)
                .scaledFont(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 160, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Button(action: close) {
                Image(systemName: "xmark")
                    .scaledFont(.system(size: 8, weight: .bold))
                    .frame(width: 14, height: 14)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || isSelected ? 1 : 0)
            .help("Close this assistant")
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 24)
        .segmentHighlight(isSelected: isSelected, hovering: hovering)
        .contentShape(Capsule())
        .foregroundStyle(isSelected ? .primary : .secondary)
        .onHover { hovering = $0 }
        .onTapGesture(perform: select)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(session.displayTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, select)
        .contextMenu {
            Button("Rename…") {
                draft = session.displayTitle
                renaming = true
            }
            Divider()
            Button("Close", action: close)
        }
        .solidPopover(isPresented: $renaming, arrowEdge: .bottom) {
            TextField("Name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .padding(AppShellTokens.paddingM)
                .onSubmit {
                    session.setCustomTitle(draft)
                    renaming = false
                }
        }
        .help(session.displayTitle)
    }
}
