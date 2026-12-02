// PROTOTYPE — side inspector for the PRD-kanban board.
//
// Slides in from the right of the kanban when a PRD or task card is
// clicked. Two reader modes:
//   - PRD reader  — title + frontmatter + structured body sections
//     (Problem Statement, User Stories, Implementation Decisions, ...)
//   - Task reader — title + parent + blocked-by + What to build +
//     Acceptance criteria + User stories covered
//
// Read-only. Generated content per card so realistic structure is
// visible without authoring full per-PRD bodies. Production reader
// will render the actual `.md` body via `MarkdownRenderer`.

import SwiftUI
import OrchestratorUI

enum InspectorTarget: Hashable {
    case prd(MockPRD.ID)
    case task(prdID: MockPRD.ID, taskID: MockTask.ID)
}

struct KanbanInspector: View {
    let target: InspectorTarget
    let prds: [MockPRD]
    let onClose: () -> Void
    /// Resizable width — owned by the parent so it persists across
    /// inspector open/close. Bound to the resize handle on the
    /// leading edge.
    @Binding var width: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            ResizeHandle(width: $width)
            VStack(spacing: 0) {
                header
                Divider().opacity(0.6)
                ScrollView {
                    content
                        .padding(AppShellTokens.paddingL)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(width: max(0, width))
        .background(AppShellTokens.panelBackground, in: Rectangle())
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            switch resolved {
            case .none:
                Text("Nothing selected").font(.system(size: 12, weight: .semibold))
            case .prd(let prd):
                Image(systemName: "doc.text")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("PRD_\(prd.number)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text(prd.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            case .task(let prd, let task):
                Image(systemName: "checklist")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("TASK_\(task.number)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                KindBadge(kind: task.kind)
                Text(task.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text("· PRD_\(prd.number)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close inspector")
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(AppShellTokens.gripBackground, in: Rectangle())
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        switch resolved {
        case .none:
            Text("Card no longer available.").foregroundStyle(.secondary)
        case .prd(let prd):
            PRDReader(prd: prd)
        case .task(let prd, let task):
            TaskReader(prd: prd, task: task)
        }
    }

    private enum Resolved {
        case none
        case prd(MockPRD)
        case task(MockPRD, MockTask)
    }

    private var resolved: Resolved {
        switch target {
        case .prd(let id):
            guard let prd = prds.first(where: { $0.id == id }) else { return .none }
            return .prd(prd)
        case .task(let prdID, let taskID):
            guard let prd = prds.first(where: { $0.id == prdID }),
                  let task = prd.tasks.first(where: { $0.id == taskID }) else { return .none }
            return .task(prd, task)
        }
    }
}

// MARK: - PRD reader

private struct PRDReader: View {
    let prd: MockPRD

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            // Title block
            VStack(alignment: .leading, spacing: 4) {
                Text(prd.title)
                    .font(.system(size: 16, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    MetaPill(icon: "tag", label: "PRD_\(prd.number)")
                    StagePill(label: prd.stage.rawValue, color: prd.stage.color)
                    MetaPill(icon: "clock", label: ageLabel(prd.ageDays))
                    Spacer()
                }
            }

            // Task summary
            if !prd.tasks.isEmpty {
                Section(title: "Tasks") {
                    HStack(spacing: 10) {
                        ForEach(TaskStage.allCases) { stage in
                            let n = prd.taskCounts[stage] ?? 0
                            if n > 0 {
                                HStack(spacing: 4) {
                                    StageDot(color: stage.color)
                                    Text("\(n)")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    Text(stage.rawValue)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                    }
                }
            }

            // Problem
            Section(title: "Problem Statement") {
                Text(MockPRDContent.problem(for: prd))
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Solution
            Section(title: "Solution") {
                Text(MockPRDContent.solution(for: prd))
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // User stories
            Section(title: "User Stories") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(MockPRDContent.userStories(for: prd).enumerated()), id: \.offset) { idx, story in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(idx + 1).")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(story)
                                .font(.system(size: 12))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            // Implementation decisions
            Section(title: "Implementation Decisions") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(MockPRDContent.decisions(for: prd), id: \.self) { d in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Text(d)
                                .font(.system(size: 12))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            // Out of scope
            Section(title: "Out of Scope") {
                Text(MockPRDContent.outOfScope(for: prd))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func ageLabel(_ days: Int) -> String {
        switch days {
        case 0: return "today"
        case 1: return "1d ago"
        default: return "\(days)d ago"
        }
    }
}

// MARK: - Task reader

private struct TaskReader: View {
    let prd: MockPRD
    let task: MockTask

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title)
                    .font(.system(size: 16, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    MetaPill(icon: "tag", label: "TASK_\(task.number)")
                    KindBadge(kind: task.kind)
                    StagePill(label: task.stage.rawValue, color: task.stage.color)
                    Spacer()
                }
            }

            if let agent = task.aiWorking {
                AIWorkingStrip(agent: agent)
            }

            Section(title: "Parent PRD") {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("PRD_\(prd.number)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(prd.title)
                        .font(.system(size: 12))
                }
            }

            Section(title: "Blocked by") {
                let blockers = MockTaskContent.blockers(for: task, in: prd)
                if blockers.isEmpty {
                    Text("None — can start immediately")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(blockers, id: \.self) { b in
                            HStack(spacing: 6) {
                                Image(systemName: "link")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                Text(b)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section(title: "What to build") {
                Text(MockTaskContent.whatToBuild(for: task, in: prd))
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section(title: "Acceptance criteria") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(MockTaskContent.acceptance(for: task), id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: task.stage == .done ? "checkmark.square" : "square")
                                .font(.system(size: 11))
                                .foregroundStyle(task.stage == .done ? Color.green.opacity(0.9) : .secondary)
                            Text(line)
                                .font(.system(size: 12))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Section(title: "User stories covered") {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(MockTaskContent.coveredStories(for: task, in: prd), id: \.self) { us in
                        Text(us)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - Shared bits

private struct Section<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.tertiary)
            content
        }
    }
}

private struct MetaPill: View {
    let icon: String
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .medium))
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule().fill(Color.secondary.opacity(0.15))
        )
    }
}

private struct StagePill: View {
    let label: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            StageDot(color: color)
            Text(label)
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule().fill(color.opacity(0.18))
        )
    }
}

// MARK: - Mock content generators

enum MockPRDContent {
    static func problem(for prd: MockPRD) -> String {
        "Today, \(prd.title.lowercased()) is awkward to handle in Orchestrator. Users in stage `\(prd.stage.rawValue)` typically discover the gap when they reach the moment of trying it for real and notice the workflow is missing or fragmented. We want a single, predictable surface for it."
    }

    static func solution(for prd: MockPRD) -> String {
        "Land a focused module that owns this concern end-to-end, surfaces the right affordances in the V2 sidebar's Library zone, and stays consistent with the existing PRD/task pipeline conventions. The goal is no new mental model — only a new (or repaired) capability."
    }

    static func userStories(for prd: MockPRD) -> [String] {
        var out: [String] = [
            "As a user of \(prd.title), I want a clear entry point in the sidebar so I can reach the feature without searching.",
            "As a Project Manager Claude, I want this feature to honor the existing channel + subagent dispatch contract so I don't need new wiring."
        ]
        if !prd.tasks.isEmpty {
            out.append("As a contributor, I want each in-progress task to be discoverable from the PRD card so I can see implementation status at a glance.")
        }
        if prd.stage == .qa || prd.stage == .done {
            out.append("As a reviewer, I want a visible signal when QA has signed off so I know it's safe to merge.")
        }
        out.append("As a future-me, I want the PRD body to describe the *what* and *why*, not the implementation, so it survives refactors.")
        return out
    }

    static func decisions(for prd: MockPRD) -> [String] {
        var d: [String] = [
            "Lives under `.orchestrator/` so it's repo-committed and not stuck in `~/Library/Application Support`.",
            "No new schema fields on `state.json` — additive optional only if anything persists.",
            "Render via the existing MarkdownRenderer (~200 LOC) instead of pulling in a markdown dependency."
        ]
        if !prd.tasks.isEmpty {
            d.append("Tasks live as rows in the kanban store keyed by `(prd_key, key)` — `key` is `TASK_<n>-<AFK|HITL>-<slug>` (PRD_34 / ADR_0008). The type marker is encoded in the key AND a dedicated `type` column.")
        }
        if prd.stage == .inProgress || prd.stage == .qa {
            d.append("Work is decomposed into tracer-bullet vertical slices via `/orc-to-tasks`. Each slice is demoable on its own.")
        }
        return d
    }

    static func outOfScope(for prd: MockPRD) -> String {
        "Multi-user collaboration; cloud sync; per-stage automation rules; cross-project rollups. These are deliberately deferred — the kanban handles single-user, single-project flow first, and the dispatch model stays unchanged."
    }
}

enum MockTaskContent {
    static func blockers(for task: MockTask, in prd: MockPRD) -> [String] {
        // Pretend earlier tasks (by number) might block later ones in
        // todo / in-progress stages.
        guard task.stage == .todo || task.stage == .inProgress else { return [] }
        return prd.tasks
            .filter { $0.number < task.number && $0.stage != .done }
            .map { "TASK_\($0.number) — \($0.title)" }
    }

    static func whatToBuild(for task: MockTask, in prd: MockPRD) -> String {
        "Implement the vertical slice covering \(task.title.lowercased()). The slice should cut end-to-end through every layer that participates in the behavior — schema, control, UI, and any tests the project's existing pattern calls for. Refer to PRD_\(prd.number) Implementation Decisions before deciding on module shape; this task does not re-decide architecture."
    }

    static func acceptance(for task: MockTask) -> [String] {
        var out: [String] = [
            "Behavior is reachable from its production entry point (not just a unit test).",
            "Type checker is green; project test command passes."
        ]
        if task.kind == .hitl {
            out.append("Human checkpoint acknowledged before merging (architectural review / design call).")
        } else {
            out.append("No new external dependencies introduced.")
        }
        out.append("Manual smoke matches the description above (one happy path + one failure path).")
        return out
    }

    static func coveredStories(for task: MockTask, in prd: MockPRD) -> [String] {
        // Map the task number into a US range deterministically so the
        // mock looks plausible.
        let count = max(1, min(3, task.number % 3 + 1))
        return (1...count).map { i in
            "US-\(((task.number - 1) * 2 + i) % max(1, prd.tasks.count) + 1) from PRD_\(prd.number)"
        }
    }
}

// MARK: - Resize handle

/// Slim vertical drag handle on the inspector's leading edge. Drag
/// left → inspector grows; drag right → inspector shrinks. No bounds
/// — the prototype lets you go full-width or near-zero so you can
/// stress-test what either extreme feels like.
private struct ResizeHandle: View {
    @Binding var width: CGFloat
    @State private var dragStartWidth: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 6)
            .contentShape(Rectangle())
            .overlay(
                // Subtle visible grip — three short dashes vertically
                // centered. Doesn't dominate the eye.
                VStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule()
                            .fill(Color.secondary.opacity(0.5))
                            .frame(width: 2, height: 14)
                    }
                }
            )
            .background(AppShellTokens.gripBackground, in: Rectangle())
            .onHover { hovering in
                if hovering { NSCursor.resizeLeftRight.push() }
                else        { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragStartWidth == nil { dragStartWidth = width }
                        // Drag in -x direction grows the inspector
                        // because the handle sits on its leading edge.
                        width = (dragStartWidth ?? width) - value.translation.width
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                    }
            )
    }
}
