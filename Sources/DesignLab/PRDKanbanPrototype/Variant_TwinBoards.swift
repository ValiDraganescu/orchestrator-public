// PROTOTYPE variant — Twin Boards (winning variant).
// PRD kanban on top (5 stages, fixed). Click a PRD card to focus its
// tasks in the bottom task-kanban (4 stages). No PRD selected = the
// task board is empty / "pick a PRD above".
//
// Drag-and-drop:
//   - PRD cards drag between the 5 PRD-stage columns.
//   - Task cards drag between the 4 task-stage columns of the
//     currently focused PRD.
//   - In-memory only — the PROTOTYPE rule. Production will wire the
//     same gestures to `mv` on disk.
//
// AI Working indicator:
//   - When a `MockTask.aiWorking` is non-nil, the task card grows a
//     full-width accented bottom strip: animated ring + sparkles icon +
//     "AI Working — <agent>". Strip is hidden when aiWorking is nil.

import SwiftUI
import OrchestratorUI
import UniformTypeIdentifiers

struct Variant_TwinBoards: View {
    /// Mutable copy of `MockData.prds` so DnD can mutate stages /
    /// tasks. PROTOTYPE rule: in-memory only.
    @State private var prds: [MockPRD] = MockData.prds
    @State private var focusedPRD: MockPRD.ID? = MockData.prds.first { $0.stage == .inProgress }?.id
    @State private var dropTargetPRDStage: PRDStage?
    @State private var dropTargetTaskStage: TaskStage?
    /// Inspector dock target on the right edge. PRD card click =
    /// focus tasks + open PRD reader; task card click = open task
    /// reader; re-clicking the same card toggles the inspector
    /// closed.
    @State private var inspector: InspectorTarget?
    /// Inspector width — survives open/close so the user-resized
    /// width persists in the session. Default chosen so on first open
    /// only ~1 column of kanban remains visible.
    @State private var inspectorWidth: CGFloat = 520
    /// Card id currently flashing as feedback after a "Run PM" click.
    /// Cleared 600ms later. PRD and task ids share the UUID namespace
    /// from the mock model, so one slot covers both.
    @State private var flashingCard: UUID?

    var body: some View {
        HStack(spacing: 0) {
            // Kanban shrinks when the inspector is open so the user
            // can still horizontally scroll the boards to reach any
            // column in the remaining width. Column heights use
            // `maxHeight: .infinity` rather than a GeometryReader-
            // driven height so width changes don't trigger a height
            // recompute mid-drag.
            VSplitView {
                prdBoard
                    .frame(minHeight: 280)
                taskBoard
                    .frame(minHeight: 240)
            }
            .frame(maxWidth: .infinity)
            if let target = inspector {
                KanbanInspector(
                    target: target,
                    prds: prds,
                    onClose: { withAnimation(.easeInOut(duration: 0.18)) { inspector = nil } },
                    width: $inspectorWidth
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private func handlePRDTap(_ prd: MockPRD) {
        // Click a card → focus its tasks AND open the inspector. Same
        // card again toggles the inspector closed but keeps the
        // bottom board focused.
        focusedPRD = prd.id
        let next: InspectorTarget = .prd(prd.id)
        withAnimation(.easeInOut(duration: 0.18)) {
            inspector = (inspector == next) ? nil : next
        }
    }

    /// PROTOTYPE — fake spawn. Flashes the card for 600ms so the user
    /// sees the click was received. Production replaces this with
    /// `addClaudeChild(...)` + a 3.5s-delayed `view.send(txt: "/orc-pm
    /// implement <abs path>\n")`.
    private func handleRunPM(cardID: UUID) {
        flashingCard = cardID
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(600)) {
            if flashingCard == cardID { flashingCard = nil }
        }
    }

    private func handleTaskTap(_ task: MockTask, in prd: MockPRD) {
        let next: InspectorTarget = .task(prdID: prd.id, taskID: task.id)
        withAnimation(.easeInOut(duration: 0.18)) {
            inspector = (inspector == next) ? nil : next
        }
    }

    // MARK: PRD board

    private var prdBoard: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
                ForEach(PRDStage.allCases) { stage in
                    prdColumn(stage)
                }
            }
            .padding(AppShellTokens.paddingL)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .background(AppShellTokens.contentBackground, in: Rectangle())
    }

    private func prdColumn(_ stage: PRDStage) -> some View {
        let items = prds.filter { $0.stage == stage }
        let isTarget = dropTargetPRDStage == stage
        return VStack(spacing: 0) {
            KanbanColumnHeader(title: stage.rawValue, count: items.count, color: stage.color)
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: AppShellTokens.paddingS) {
                    ForEach(items) { prd in
                        KanbanCardChrome(
                            onTap: { handlePRDTap(prd) },
                            selected: focusedPRD == prd.id || inspector == .prd(prd.id),
                            onRunPM: { handleRunPM(cardID: prd.id) },
                            isFlashing: flashingCard == prd.id
                        ) {
                            PRDCardMeta(prd: prd)
                        }
                        .onDrag {
                            NSItemProvider(object: NSString(string: "prd:\(prd.id.uuidString)"))
                        }
                        .onDrop(of: [.text],
                                delegate: PRDCardDropDelegate(
                                    targetPRDID: prd.id,
                                    targetStage: stage,
                                    prds: $prds,
                                    dropTarget: $dropTargetPRDStage))
                    }
                    if items.isEmpty {
                        EmptyColumnHint()
                    }
                }
                .padding(.horizontal, AppShellTokens.paddingXS)
                .padding(.bottom, AppShellTokens.paddingS)
            }
        }
        .frame(width: 220, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .fill(isTarget ? stage.color.opacity(0.12) : Color.clear)
                .animation(.easeInOut(duration: 0.15), value: isTarget)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .stroke(isTarget ? stage.color.opacity(0.6) : Color.clear,
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        )
        .onDrop(of: [.text],
                delegate: PRDColumnDropDelegate(
                    stage: stage,
                    prds: $prds,
                    dropTarget: $dropTargetPRDStage))
    }

    // MARK: Task board

    private var taskBoard: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
                if let prd = focused {
                    ForEach(TaskStage.allCases) { stage in
                        taskColumn(stage, in: prd)
                    }
                } else {
                    EmptyTaskBoardHint()
                }
            }
            .padding(AppShellTokens.paddingL)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .background(AppShellTokens.contentBackground.opacity(0.6))
    }

    private func taskColumn(_ stage: TaskStage, in prd: MockPRD) -> some View {
        let items = prd.tasks.filter { $0.stage == stage }
        let isTarget = dropTargetTaskStage == stage
        return VStack(spacing: 0) {
            KanbanColumnHeader(title: stage.rawValue, count: items.count, color: stage.color)
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: AppShellTokens.paddingS) {
                    ForEach(items) { task in
                        TaskCardRow(
                            task: task,
                            selected: inspector == .task(prdID: prd.id, taskID: task.id),
                            isFlashing: flashingCard == task.id,
                            onTap: { handleTaskTap(task, in: prd) },
                            onRunPM: { handleRunPM(cardID: task.id) }
                        )
                        .onDrag {
                            NSItemProvider(object: NSString(string: "task:\(prd.id.uuidString):\(task.id.uuidString)"))
                        }
                        .onDrop(of: [.text],
                                delegate: TaskCardDropDelegate(
                                    targetTaskID: task.id,
                                    targetStage: stage,
                                    prdID: prd.id,
                                    prds: $prds,
                                    dropTarget: $dropTargetTaskStage))
                    }
                    if items.isEmpty {
                        EmptyColumnHint()
                    }
                }
                .padding(.horizontal, AppShellTokens.paddingXS)
                .padding(.bottom, AppShellTokens.paddingS)
            }
        }
        .frame(width: 240, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .fill(isTarget ? stage.color.opacity(0.12) : Color.clear)
                .animation(.easeInOut(duration: 0.15), value: isTarget)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .stroke(isTarget ? stage.color.opacity(0.6) : Color.clear,
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        )
        .onDrop(of: [.text],
                delegate: TaskColumnDropDelegate(
                    targetStage: stage,
                    prdID: prd.id,
                    prds: $prds,
                    dropTarget: $dropTargetTaskStage))
    }

    // MARK: Helpers

    private var focused: MockPRD? {
        guard let id = focusedPRD else { return nil }
        return prds.first { $0.id == id }
    }

}

// MARK: - Drop delegates
//
// Drop semantics:
//   - Dropping a card on the COLUMN background → append at the end of
//     the target column.
//   - Dropping a card on another card → insert just before that card.
// In both cases the moved item's `stage` is updated AND it is physically
// moved within the backing array so the position persists in the
// in-memory mock store. Production will translate this to disk-level
// `mv` + a numeric `order` key in the filename or a sibling sidecar.

private struct PRDColumnDropDelegate: DropDelegate {
    let stage: PRDStage
    @Binding var prds: [MockPRD]
    @Binding var dropTarget: PRDStage?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.text])
    }

    func dropEntered(info: DropInfo) {
        dropTarget = stage
    }

    func dropExited(info: DropInfo) {
        if dropTarget == stage { dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        dropTarget = nil
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { reading, _ in
            guard let raw = reading as? String, raw.hasPrefix("prd:") else { return }
            let idStr = String(raw.dropFirst("prd:".count))
            guard let uuid = UUID(uuidString: idStr) else { return }
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.18)) {
                    PRDReorder.appendToColumn(prdID: uuid, stage: stage, in: &prds)
                }
            }
        }
        return true
    }
}

private struct PRDCardDropDelegate: DropDelegate {
    let targetPRDID: MockPRD.ID
    let targetStage: PRDStage
    @Binding var prds: [MockPRD]
    @Binding var dropTarget: PRDStage?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.text])
    }

    func dropEntered(info: DropInfo) {
        dropTarget = targetStage
    }

    func dropExited(info: DropInfo) {
        if dropTarget == targetStage { dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        dropTarget = nil
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { reading, _ in
            guard let raw = reading as? String, raw.hasPrefix("prd:") else { return }
            let idStr = String(raw.dropFirst("prd:".count))
            guard let uuid = UUID(uuidString: idStr), uuid != targetPRDID else { return }
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.18)) {
                    PRDReorder.insertBefore(prdID: uuid, beforePRDID: targetPRDID, stage: targetStage, in: &prds)
                }
            }
        }
        return true
    }
}

private struct TaskColumnDropDelegate: DropDelegate {
    let targetStage: TaskStage
    let prdID: MockPRD.ID
    @Binding var prds: [MockPRD]
    @Binding var dropTarget: TaskStage?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.text])
    }

    func dropEntered(info: DropInfo) {
        dropTarget = targetStage
    }

    func dropExited(info: DropInfo) {
        if dropTarget == targetStage { dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        dropTarget = nil
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { reading, _ in
            guard let raw = reading as? String else { return }
            let parts = raw.split(separator: ":")
            guard parts.count == 3, parts[0] == "task",
                  let droppedPRDID = UUID(uuidString: String(parts[1])),
                  droppedPRDID == prdID,
                  let taskID = UUID(uuidString: String(parts[2])) else { return }
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.18)) {
                    TaskReorder.appendToColumn(prdID: prdID, taskID: taskID, stage: targetStage, in: &prds)
                }
            }
        }
        return true
    }
}

private struct TaskCardDropDelegate: DropDelegate {
    let targetTaskID: MockTask.ID
    let targetStage: TaskStage
    let prdID: MockPRD.ID
    @Binding var prds: [MockPRD]
    @Binding var dropTarget: TaskStage?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.text])
    }

    func dropEntered(info: DropInfo) {
        dropTarget = targetStage
    }

    func dropExited(info: DropInfo) {
        if dropTarget == targetStage { dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        dropTarget = nil
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { reading, _ in
            guard let raw = reading as? String else { return }
            let parts = raw.split(separator: ":")
            guard parts.count == 3, parts[0] == "task",
                  let droppedPRDID = UUID(uuidString: String(parts[1])),
                  droppedPRDID == prdID,
                  let taskID = UUID(uuidString: String(parts[2])),
                  taskID != targetTaskID else { return }
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.18)) {
                    TaskReorder.insertBefore(prdID: prdID, taskID: taskID,
                                             beforeTaskID: targetTaskID, stage: targetStage,
                                             in: &prds)
                }
            }
        }
        return true
    }
}

// MARK: - Reorder helpers

private enum PRDReorder {
    static func appendToColumn(prdID: MockPRD.ID, stage: PRDStage, in prds: inout [MockPRD]) {
        guard let src = prds.firstIndex(where: { $0.id == prdID }) else { return }
        var item = prds.remove(at: src)
        item.stage = stage
        // Insert after the last existing item of `stage` (preserves
        // column order).
        let lastInTarget = prds.lastIndex(where: { $0.stage == stage })
        let insertAt = (lastInTarget.map { $0 + 1 }) ?? prds.endIndex
        prds.insert(item, at: insertAt)
    }

    static func insertBefore(prdID: MockPRD.ID, beforePRDID: MockPRD.ID, stage: PRDStage, in prds: inout [MockPRD]) {
        guard let src = prds.firstIndex(where: { $0.id == prdID }) else { return }
        var item = prds.remove(at: src)
        item.stage = stage
        guard let dst = prds.firstIndex(where: { $0.id == beforePRDID }) else {
            // Target gone (shouldn't happen mid-drag) — append at end.
            prds.append(item)
            return
        }
        prds.insert(item, at: dst)
    }
}

private enum TaskReorder {
    static func appendToColumn(prdID: MockPRD.ID, taskID: MockTask.ID, stage: TaskStage, in prds: inout [MockPRD]) {
        guard let pi = prds.firstIndex(where: { $0.id == prdID }),
              let ti = prds[pi].tasks.firstIndex(where: { $0.id == taskID }) else { return }
        var item = prds[pi].tasks.remove(at: ti)
        item.stage = stage
        let lastInTarget = prds[pi].tasks.lastIndex(where: { $0.stage == stage })
        let insertAt = (lastInTarget.map { $0 + 1 }) ?? prds[pi].tasks.endIndex
        prds[pi].tasks.insert(item, at: insertAt)
    }

    static func insertBefore(prdID: MockPRD.ID, taskID: MockTask.ID,
                             beforeTaskID: MockTask.ID, stage: TaskStage,
                             in prds: inout [MockPRD]) {
        guard let pi = prds.firstIndex(where: { $0.id == prdID }),
              let ti = prds[pi].tasks.firstIndex(where: { $0.id == taskID }) else { return }
        var item = prds[pi].tasks.remove(at: ti)
        item.stage = stage
        guard let dst = prds[pi].tasks.firstIndex(where: { $0.id == beforeTaskID }) else {
            prds[pi].tasks.append(item)
            return
        }
        prds[pi].tasks.insert(item, at: dst)
    }
}

// MARK: - Cards / hints

struct TaskCard: View {
    let task: MockTask
    var selected: Bool = false
    var isFlashing: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                Text("TASK_\(task.number)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                KindBadge(kind: task.kind)
                Text(task.title)
                    .font(.system(size: 11))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(AppShellTokens.paddingS)
            if let agent = task.aiWorking {
                AIWorkingStrip(agent: agent)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .fill(isFlashing ? Color.accentColor.opacity(0.25) : AppShellTokens.panelBackground)
                .animation(.easeInOut(duration: 0.18), value: isFlashing)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .stroke(strokeColor, lineWidth: strokeWidth)
        )
        .clipShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous))
    }

    private var strokeColor: Color {
        if selected { return Color.accentColor }
        if task.aiWorking != nil { return Color.accentColor.opacity(0.55) }
        return AppShellTokens.cardStroke
    }

    private var strokeWidth: CGFloat {
        if selected { return 1.5 }
        if task.aiWorking != nil { return 1 }
        return AppShellTokens.cardStrokeWidth
    }
}

/// Full-width accented bottom strip on a TaskCard when an AI agent is
/// actively working. Animated rotating ring around a `sparkles` SF
/// Symbol; label reads `AI Working — <agent>`.
struct AIWorkingStrip: View {
    let agent: String
    @State private var spin: Double = 0

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(Color.accentColor.opacity(0.25), lineWidth: 1.5)
                    .frame(width: 14, height: 14)
                Circle()
                    .trim(from: 0, to: 0.30)
                    .stroke(Color.accentColor,
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .frame(width: 14, height: 14)
                    .rotationEffect(.degrees(spin))
                Image(systemName: "sparkles")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            HStack(spacing: 0) {
                Text("AI Working — ")
                    .font(.system(size: 10, weight: .medium))
                Text(agent)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
            }
            .foregroundStyle(Color.accentColor)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppShellTokens.paddingS)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.10), in: Rectangle())
        .onAppear {
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                spin = 360
            }
        }
    }
}

struct KindBadge: View {
    let kind: TaskKind

    var body: some View {
        Text(kind.rawValue)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(kind == .afk ? Color.green.opacity(0.9) : Color.orange.opacity(0.9))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill((kind == .afk ? Color.green : Color.orange).opacity(0.15))
            )
    }
}

/// Task card with hover-revealed "Run PM" play button. Mirrors the
/// affordance baked into `KanbanCardChrome` for PRD cards.
private struct TaskCardRow: View {
    let task: MockTask
    let selected: Bool
    let isFlashing: Bool
    let onTap: () -> Void
    let onRunPM: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            TaskCard(task: task, selected: selected, isFlashing: isFlashing)
                .overlay(alignment: .topTrailing) {
                    if hovering {
                        Button(action: onRunPM) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.accentColor))
                                .shadow(color: .black.opacity(0.25), radius: 3, x: 0, y: 1)
                        }
                        .buttonStyle(.plain)
                        .padding(5)
                        .help("Run PM (/orc-pm implement <task path>)")
                        .transition(.opacity)
                    }
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.12), value: hovering)
    }
}

private struct EmptyColumnHint: View {
    var body: some View {
        Text("—")
            .font(.system(size: 11))
            .foregroundStyle(.secondary.opacity(0.4))
            .frame(maxWidth: .infinity)
            .padding(.vertical, AppShellTokens.paddingM)
    }
}

private struct EmptyTaskBoardHint: View {
    var body: some View {
        HStack {
            Spacer()
            Text("Pick a PRD above to see its tasks here.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(AppShellTokens.paddingXL)
    }
}
