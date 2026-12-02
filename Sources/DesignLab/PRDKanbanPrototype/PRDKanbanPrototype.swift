// PROTOTYPE — winning variant integrated into the Library zone.
//
// Twin Boards became the chosen presentation for the PRDs Library
// entry. Click the "PRDs" row in the Library zone of the sidebar
// preview → the right pane renders `PRDKanbanBoard`. Tasks live only
// here, focused by the selected PRD card.
//
// Mock data only — no real disk reads, no real mutations. The drag
// gestures + DnD targets are wired in `Variant_TwinBoards.swift` and
// mutate the in-memory `prds` array; production will translate the
// same gestures into `mv` on disk.

import SwiftUI
import OrchestratorUI

struct PRDKanbanBoard: View {
    var body: some View {
        Variant_TwinBoards()
            .background(AppShellTokens.contentBackground, in: Rectangle())
    }
}

// MARK: - Shared stage model

enum PRDStage: String, CaseIterable, Identifiable {
    case triage      = "triage"
    case todo        = "todo"
    case inProgress  = "in-progress"
    case qa          = "qa"
    case done        = "done"
    var id: String { rawValue }

    var color: Color {
        switch self {
        case .triage:     return Color(red: 0.55, green: 0.55, blue: 0.60)
        case .todo:       return Color(red: 0.42, green: 0.55, blue: 0.75)
        case .inProgress: return Color(red: 0.85, green: 0.62, blue: 0.30)
        case .qa:         return Color(red: 0.62, green: 0.50, blue: 0.78)
        case .done:       return Color(red: 0.40, green: 0.70, blue: 0.50)
        }
    }
}

enum TaskStage: String, CaseIterable, Identifiable {
    case todo        = "todo"
    case inProgress  = "in-progress"
    case qa          = "qa"
    case done        = "done"
    var id: String { rawValue }

    var color: Color {
        switch self {
        case .todo:       return Color(red: 0.42, green: 0.55, blue: 0.75)
        case .inProgress: return Color(red: 0.85, green: 0.62, blue: 0.30)
        case .qa:         return Color(red: 0.62, green: 0.50, blue: 0.78)
        case .done:       return Color(red: 0.40, green: 0.70, blue: 0.50)
        }
    }
}

enum TaskKind: String { case afk = "AFK", hitl = "HITL" }

struct MockTask: Identifiable, Hashable {
    let id = UUID()
    let number: Int
    let title: String
    let kind: TaskKind
    var stage: TaskStage
    /// When non-nil, an AI agent is actively working on this task —
    /// drives the "AI Working" strip on the task card. Value is the
    /// agent name (e.g. `backend`, `frontend`).
    var aiWorking: String?
}

struct MockPRD: Identifiable, Hashable {
    let id = UUID()
    let number: Int
    let title: String
    var stage: PRDStage
    let ageDays: Int
    var tasks: [MockTask]

    var taskCounts: [TaskStage: Int] {
        Dictionary(grouping: tasks, by: \.stage).mapValues(\.count)
    }
}

// MARK: - Mock data

enum MockData {
    static let prds: [MockPRD] = [
        // ── triage (8) ────────────────────────────────────────────
        MockPRD(number: 15, title: "PRD kanban UX",
                stage: .triage, ageDays: 0, tasks: []),
        MockPRD(number: 16, title: "Sidebar Library zone scroll perf",
                stage: .triage, ageDays: 1, tasks: []),
        MockPRD(number: 17, title: "Cross-project unread aggregation",
                stage: .triage, ageDays: 3, tasks: []),
        MockPRD(number: 20, title: "Worker auto-recovery on Claude crash",
                stage: .triage, ageDays: 4, tasks: []),
        MockPRD(number: 21, title: "Vault sync conflict surfacing",
                stage: .triage, ageDays: 5, tasks: []),
        MockPRD(number: 22, title: "Terminal scrollback persistence opt-in",
                stage: .triage, ageDays: 6, tasks: []),
        MockPRD(number: 23, title: "Drag-and-drop PRD/task DnD in production sidebar",
                stage: .triage, ageDays: 7, tasks: []),
        MockPRD(number: 24, title: "Slash command autocomplete polish",
                stage: .triage, ageDays: 9, tasks: []),

        // ── todo (7) ──────────────────────────────────────────────
        MockPRD(number: 1, title: "macUI smoke test",
                stage: .todo, ageDays: 4,
                tasks: [
                    .init(number: 1, title: "Vendor accessibility helper into Sources/macUI",
                          kind: .afk, stage: .todo),
                    .init(number: 2, title: "Wire SmokeTest target in Package.swift",
                          kind: .afk, stage: .todo),
                    .init(number: 3, title: "Decide on permission-prompt UX",
                          kind: .hitl, stage: .todo),
                ]),
        MockPRD(number: 2, title: "iOS app skeleton (vault rebuild)",
                stage: .todo, ageDays: 6,
                tasks: [
                    .init(number: 1, title: "Schema parity with macOS vault file",
                          kind: .afk, stage: .todo),
                    .init(number: 2, title: "Sign-in flow with Apple ID gate",
                          kind: .hitl, stage: .todo),
                ]),
        MockPRD(number: 25, title: "Subagent dispatch retries",
                stage: .todo, ageDays: 8, tasks: []),
        MockPRD(number: 26, title: "Run-configuration env-var inheritance",
                stage: .todo, ageDays: 10, tasks: []),
        MockPRD(number: 27, title: "Sidebar search highlighting",
                stage: .todo, ageDays: 11, tasks: []),
        MockPRD(number: 28, title: "Per-project narration voice selection",
                stage: .todo, ageDays: 12, tasks: []),
        MockPRD(number: 29, title: "Bridge client reconnect backoff",
                stage: .todo, ageDays: 14, tasks: []),

        // ── in-progress (6) — one PRD with 12 tasks for task-overflow
        MockPRD(number: 18, title: "Worktree merge-back surface in V2",
                stage: .inProgress, ageDays: 2,
                tasks: [
                    .init(number: 1, title: "Detect dirty worktree on merge",
                          kind: .afk, stage: .done),
                    .init(number: 2, title: "Merge-back sheet in V2 sidebar",
                          kind: .afk, stage: .inProgress, aiWorking: "frontend"),
                    .init(number: 3, title: "Confirm cleanup semantics for `--force`",
                          kind: .hitl, stage: .todo),
                    .init(number: 4, title: "Remote-branch delete toggle",
                          kind: .afk, stage: .todo),
                ]),
        MockPRD(number: 3, title: "macUI driver",
                stage: .inProgress, ageDays: 11,
                tasks: [
                    .init(number: 1, title: "Element tree dump command",
                          kind: .afk, stage: .qa, aiWorking: "qa"),
                    .init(number: 2, title: "Click-by-AX-path command",
                          kind: .afk, stage: .inProgress, aiWorking: "backend"),
                    .init(number: 3, title: "Permission-revoked fallback path",
                          kind: .afk, stage: .todo),
                    .init(number: 4, title: "Screen-recording integration",
                          kind: .hitl, stage: .todo),
                    .init(number: 5, title: "Coordinate-space normalization across displays",
                          kind: .afk, stage: .inProgress, aiWorking: "backend"),
                    .init(number: 6, title: "Keyboard-input synthesis path",
                          kind: .afk, stage: .todo),
                    .init(number: 7, title: "Window-focus restore after action",
                          kind: .afk, stage: .qa),
                    .init(number: 8, title: "Diagnose Accessibility-API rate limits",
                          kind: .hitl, stage: .inProgress, aiWorking: "review"),
                    .init(number: 9, title: "MCP wrapper for click/type",
                          kind: .afk, stage: .done),
                    .init(number: 10, title: "Coalesce repeated reads",
                          kind: .afk, stage: .done),
                    .init(number: 11, title: "Failure-mode taxonomy doc",
                          kind: .afk, stage: .todo),
                    .init(number: 12, title: "Smoke test across Calculator + Mail + Finder",
                          kind: .afk, stage: .todo),
                ]),
        MockPRD(number: 30, title: "Per-PRD task counter migration",
                stage: .inProgress, ageDays: 1,
                tasks: [
                    .init(number: 1, title: "Bootstrap counter from disk scan",
                          kind: .afk, stage: .done),
                    .init(number: 2, title: "Allocator endpoint", kind: .afk, stage: .done),
                ]),
        MockPRD(number: 31, title: "DesignLab → V2 sidebar port",
                stage: .inProgress, ageDays: 5, tasks: []),
        MockPRD(number: 32, title: "Channel ring-buffer overflow telemetry",
                stage: .inProgress, ageDays: 6, tasks: []),
        MockPRD(number: 33, title: "Slash command hot-reload race",
                stage: .inProgress, ageDays: 8, tasks: []),

        // ── qa (5) ────────────────────────────────────────────────
        MockPRD(number: 19, title: "Channel persistence across restarts",
                stage: .qa, ageDays: 7,
                tasks: [
                    .init(number: 1, title: "Append-only inbox log per session",
                          kind: .afk, stage: .qa),
                    .init(number: 2, title: "Replay on subscribe within window",
                          kind: .afk, stage: .qa, aiWorking: "review"),
                    .init(number: 3, title: "GC policy for old sessions",
                          kind: .afk, stage: .done),
                ]),
        MockPRD(number: 34, title: "Multiline command palette",
                stage: .qa, ageDays: 9, tasks: []),
        MockPRD(number: 35, title: "Sound-toggle in menu bar",
                stage: .qa, ageDays: 10, tasks: []),
        MockPRD(number: 36, title: "PRD migration on re-init",
                stage: .qa, ageDays: 12, tasks: []),
        MockPRD(number: 37, title: "Force re-init confirmation copy",
                stage: .qa, ageDays: 13, tasks: []),

        // ── done (9) ──────────────────────────────────────────────
        MockPRD(number: 14, title: "Bridge server (Go + Coolify)",
                stage: .done, ageDays: 20,
                tasks: [
                    .init(number: 1, title: "Token rotation endpoint",
                          kind: .afk, stage: .done),
                    .init(number: 2, title: "Coolify deploy manifest",
                          kind: .afk, stage: .done),
                ]),
        MockPRD(number: 13, title: "Per-project MCP server isolation",
                stage: .done, ageDays: 28, tasks: []),
        MockPRD(number: 12, title: "Narrate Claude Code session outputs via TTS",
                stage: .done, ageDays: 31, tasks: []),
        MockPRD(number: 11, title: "Orchestrator real terminals",
                stage: .done, ageDays: 38, tasks: []),
        MockPRD(number: 10, title: "Bridge client (mac wiring)",
                stage: .done, ageDays: 42, tasks: []),
        MockPRD(number: 9, title: "Port password manager local",
                stage: .done, ageDays: 49, tasks: []),
        MockPRD(number: 8, title: "Orchestrator real passwords",
                stage: .done, ageDays: 53, tasks: []),
        MockPRD(number: 7, title: "Vertical app tabs sidebar",
                stage: .done, ageDays: 60, tasks: []),
        MockPRD(number: 6, title: "Orchestrator shell",
                stage: .done, ageDays: 64, tasks: []),
    ]

    static func prds(in stage: PRDStage) -> [MockPRD] {
        prds.filter { $0.stage == stage }
    }
}

// MARK: - Shared card pieces

struct PRDCardMeta: View {
    let prd: MockPRD
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(spacing: 6) {
                Text("PRD_\(prd.number)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                StageDot(color: prd.stage.color)
                Text(prd.stage.rawValue)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(ageLabel(prd.ageDays))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary.opacity(0.7))
            }
            Text(prd.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !prd.tasks.isEmpty {
                TaskProgressBar(counts: prd.taskCounts, total: prd.tasks.count)
                TaskCountRow(counts: prd.taskCounts)
            } else {
                Text("no tasks yet")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary.opacity(0.6))
            }
        }
    }

    private func ageLabel(_ days: Int) -> String {
        switch days {
        case 0: return "today"
        case 1: return "1d"
        default: return "\(days)d"
        }
    }
}

struct StageDot: View {
    let color: Color
    var body: some View {
        Circle().fill(color).frame(width: 6, height: 6)
    }
}

struct TaskProgressBar: View {
    let counts: [TaskStage: Int]
    let total: Int

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(TaskStage.allCases) { stage in
                    let n = counts[stage] ?? 0
                    if n > 0 {
                        Rectangle()
                            .fill(stage.color)
                            .frame(width: geo.size.width * CGFloat(n) / CGFloat(total))
                    }
                }
            }
        }
        .frame(height: 3)
        .clipShape(Capsule())
    }
}

struct TaskCountRow: View {
    let counts: [TaskStage: Int]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(TaskStage.allCases) { stage in
                let n = counts[stage] ?? 0
                if n > 0 {
                    HStack(spacing: 3) {
                        StageDot(color: stage.color)
                        Text("\(n)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct KanbanCardChrome<Content: View>: View {
    let onTap: (() -> Void)?
    let selected: Bool
    /// Optional hover-revealed "Run PM" affordance. When non-nil, a
    /// small accent play button fades in at the top-right of the card
    /// while the cursor hovers. Click invokes the closure — independent
    /// of `onTap`.
    var onRunPM: (() -> Void)? = nil
    /// 600ms accent flash applied to the card background. Owner toggles
    /// the flag; chrome animates the fill.
    var isFlashing: Bool = false
    @ViewBuilder var content: Content

    @State private var hovering = false

    var body: some View {
        Button(action: { onTap?() }) {
            content
                .padding(AppShellTokens.paddingM)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                        .fill(isFlashing ? Color.accentColor.opacity(0.25) : AppShellTokens.panelBackground)
                        .animation(.easeInOut(duration: 0.18), value: isFlashing)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                        .stroke(selected ? Color.accentColor : AppShellTokens.cardStroke,
                                lineWidth: selected ? 1.5 : AppShellTokens.cardStrokeWidth)
                )
                .overlay(alignment: .topTrailing) {
                    if let onRunPM, hovering {
                        Button(action: onRunPM) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(Color.accentColor))
                                .shadow(color: .black.opacity(0.25), radius: 3, x: 0, y: 1)
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                        .help("Run PM (/orc-pm implement <path>)")
                        .transition(.opacity)
                    }
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.12), value: hovering)
    }
}

struct KanbanColumnHeader: View {
    let title: String
    let count: Int
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            StageDot(color: color)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
            Text("\(count)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Capsule().fill(Color.secondary.opacity(0.15))
                )
            Spacer()
        }
        .padding(.horizontal, AppShellTokens.paddingS)
        .padding(.vertical, AppShellTokens.paddingS)
    }
}
