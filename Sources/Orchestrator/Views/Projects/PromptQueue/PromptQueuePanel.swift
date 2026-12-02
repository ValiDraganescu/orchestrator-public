import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// "Up next" under an agent's terminal: prompts lined up for after its
/// current turn, sent one per finished turn by `PromptQueueDispatcher`
/// (`Sources/OrchestratorCore/PromptQueue/CLAUDE.md`). The header always
/// shows (count, countdown or why it holds, pause, send next); the list and
/// the input open below it.
struct PromptQueuePanel: View {
    @ObservedObject var session: TerminalSession
    @EnvironmentObject private var store: TerminalStore
    @State private var draft = ""

    private var dispatcher: PromptQueueDispatcher { store.promptQueue }

    var body: some View {
        // The header is a floating glass capsule under the terminal sheet;
        // the list and the input open below it on a content card (rows are
        // content, never glass).
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            header
                .padding(.horizontal, AppShellTokens.paddingXS)
                .glassCapsule()
            if session.promptQueuePanelOpen {
                VStack(spacing: 0) {
                    if !session.promptQueue.isEmpty {
                        list
                        Divider()
                    }
                    input
                }
                .background(
                    AppShellTokens.panelBackground,
                    in: RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                )
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Button {
                session.promptQueuePanelOpen.toggle()
                if session.promptQueuePanelOpen { session.promptQueueFocusToken += 1 }
            } label: {
                HStack(spacing: AppShellTokens.paddingXS) {
                    Image(systemName: session.promptQueuePanelOpen ? "chevron.down" : "chevron.right")
                        .scaledFont(.system(size: 9, weight: .semibold))
                        .frame(width: 10)
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    Text("Up next")
                        .scaledFont(.system(size: 11, weight: .semibold))
                    if !session.promptQueue.isEmpty {
                        Text("\(session.promptQueue.count)")
                            .scaledFont(.system(size: 10, weight: .semibold).monospacedDigit())
                            .padding(.horizontal, 5)
                            .background(Capsule().fill(Color.accentColor.opacity(session.promptQueuePaused ? 0.25 : 0.6)))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Prompts sent to this agent one at a time, after each turn it finishes (View ▸ Up Next, ⌥⌘U)")

            status
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: AppShellTokens.paddingS)

            if !session.promptQueue.isEmpty {
                Button {
                    dispatcher.setPaused(!session.promptQueuePaused, session)
                } label: {
                    Image(systemName: session.promptQueuePaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.borderless)
                .help(session.promptQueuePaused ? "Resume: send after the next finished turn" : "Pause: nothing goes out on its own")

                Button("Send next") { dispatcher.sendNow(session) }
                    .buttonStyle(.borderless)
                    .scaledFont(.system(size: 11))
                    .disabled(!session.isRunning)
                    .help("Type the first prompt into the agent now")
            }
        }
        .scaledFont(.system(size: 11))
        .foregroundStyle(AppShellTokens.secondaryInk)
        .padding(.horizontal, AppShellTokens.paddingM)
        .frame(height: 30)
    }

    @ViewBuilder
    private var status: some View {
        if let sendAt = session.promptQueueSendAt {
            HStack(spacing: AppShellTokens.paddingXS) {
                Text("Sending in")
                Text(timerInterval: Date.now...max(sendAt, Date.now), countsDown: true)
                    .monospacedDigit()
                Button("Cancel") { dispatcher.cancelCountdown(session) }
                    .buttonStyle(.borderless)
            }
            .foregroundStyle(Color.accentColor)
        } else if session.promptQueue.isEmpty {
            EmptyView()
        } else if let hold = session.promptQueueHold {
            Text(hold.label)
                .foregroundStyle(hold == .paused ? Color.secondary : AppShellTokens.warningDot)
        } else {
            Text("Sends when the agent finishes a turn")
        }
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(session.promptQueue.enumerated()), id: \.element.id) { index, item in
                    PromptQueueRow(
                        index: index,
                        item: item,
                        isLast: index == session.promptQueue.count - 1,
                        canSend: session.isRunning,
                        actions: rowActions
                    )
                    .dropDestination(for: String.self) { ids, _ in
                        guard let raw = ids.first, let id = UUID(uuidString: raw) else { return false }
                        dispatcher.move(id, to: index, in: session)
                        return true
                    }
                }
            }
        }
        .frame(maxHeight: min(CGFloat(session.promptQueue.count) * 44, 176))
    }

    private var rowActions: PromptQueueRow.Actions {
        PromptQueueRow.Actions(
            update: { id, text in dispatcher.update(id, text: text, in: session) },
            remove: { id in dispatcher.remove(id, from: session) },
            move: { id, to in dispatcher.move(id, to: to, in: session) },
            send: { id in dispatcher.sendNow(session, id: id) }
        )
    }

    // MARK: Input

    private var input: some View {
        HStack(alignment: .bottom, spacing: AppShellTokens.paddingS) {
            ZStack(alignment: .topLeading) {
                PromptInputView(
                    text: $draft,
                    focusToken: session.promptQueueFocusToken,
                    onSubmit: { front in add(front: front) },
                    onCancel: { session.promptQueuePanelOpen = false }
                )
                if draft.isEmpty {
                    Text("A prompt for after this turn…  ⌘↩ adds, ⇧⌘↩ adds first")
                        .scaledFont(.system(size: 12))
                        .foregroundStyle(AppShellTokens.tertiaryInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 58)
            .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).fill(AppShellTokens.contentBackground))
            .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))

            Button("Add") { add(front: false) }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(AppShellTokens.paddingM)
    }

    private func add(front: Bool) {
        guard dispatcher.add(draft, to: session, atFront: front) != nil else { return }
        draft = ""
    }
}

/// One queued prompt: its place, the text (double-click edits), and on
/// hover move up / down, send now, remove. Drag it onto another row to
/// move it there.
private struct PromptQueueRow: View {
    struct Actions {
        var update: (UUID, String) -> Void
        var remove: (UUID) -> Void
        var move: (UUID, Int) -> Void
        var send: (UUID) -> Void
    }

    let index: Int
    let item: QueuedPrompt
    let isLast: Bool
    let canSend: Bool
    let actions: Actions
    @State private var hovering = false
    @State private var editing = false
    @State private var editText = ""
    @State private var focusToken = 0

    var body: some View {
        HStack(alignment: .top, spacing: AppShellTokens.paddingS) {
            Text("\(index + 1)")
                .scaledFont(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .frame(width: 16, alignment: .trailing)
                .padding(.top, 2)
            if editing {
                PromptInputView(
                    text: $editText,
                    focusToken: focusToken,
                    onSubmit: { _ in save() },
                    onCancel: { editing = false }
                )
                .frame(height: 58)
                .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall).fill(AppShellTokens.contentBackground))
                Button("Save") { save() }
                    .scaledFont(.system(size: 11))
            } else {
                Text(item.text)
                    .scaledFont(.system(size: 12))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { beginEdit() }
                    .help(item.text)
                if hovering {
                    HStack(spacing: 2) {
                        iconButton("arrow.up", "Move up", disabled: index == 0) { actions.move(item.id, index - 1) }
                        iconButton("arrow.down", "Move down", disabled: isLast) { actions.move(item.id, index + 1) }
                        iconButton("pencil", "Edit (or double-click)") { beginEdit() }
                        iconButton("paperplane", "Send this now", disabled: !canSend) { actions.send(item.id) }
                        iconButton("xmark", "Remove") { actions.remove(item.id) }
                    }
                }
            }
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, AppShellTokens.paddingXS)
        .background(hovering ? Color.primary.opacity(0.05) : Color.clear, in: Rectangle())
        .onHover { hovering = $0 }
        .draggable(item.id.uuidString)
        .contextMenu {
            Button("Edit") { beginEdit() }
            Button("Send Now") { actions.send(item.id) }.disabled(!canSend)
            Button("Move to Top") { actions.move(item.id, 0) }.disabled(index == 0)
            Divider()
            Button("Remove") { actions.remove(item.id) }
        }
    }

    private func iconButton(_ symbol: String, _ help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 10, weight: .semibold))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .help(help)
    }

    private func beginEdit() {
        editText = item.text
        editing = true
        focusToken += 1
    }

    private func save() {
        actions.update(item.id, editText)
        editing = false
    }
}
