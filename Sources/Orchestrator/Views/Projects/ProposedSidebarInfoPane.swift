import SwiftUI
import OrchestratorUI
import OrchestratorCore
import OrchestratorShared

// MARK: - Info pane (mode switcher + Channel / Runs content)

struct ProposedSidebarInfoPane: View {
    @Binding var infoMode: InfoMode
    /// Live run sessions in the currently-selected project. Each
    /// element is a reference-type `OrchestratorCore.RunSession`; rows
    /// observe their own session via `RunSessionRow` so a status
    /// flip re-renders just that row, not the whole pane.
    let runs: [RunSession]
    @Binding var focusedRunID: UUID?
    let selection: SidebarItem
    /// Project root — used to aggregate Claude descendants when no
    /// specific session is selected (so the channel pane shows the
    /// project's combined inter-agent feed instead of a blank state).
    @ObservedObject var root: RootProject
    let projectPath: String?
    let onAction: (String) -> Void
    @EnvironmentObject private var broker: Broker

    var body: some View {
        VStack(spacing: 0) {
            infoPaneHeader
            Divider()
            Group {
                switch infoMode {
                case .channel: channelPane
                case .runs: runSessionsPane
                }
            }
        }
    }

    private var infoPaneHeader: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            ForEach(InfoMode.allCases, id: \.self) { mode in
                Button {
                    infoMode = mode
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: iconName(for: mode))
                            .scaledFont(.system(size: 10))
                        Text(mode.rawValue)
                            .scaledFont(.system(size: 11, weight: infoMode == mode ? .semibold : .regular))
                        if mode == .runs {
                            Text("\(runningCount)")
                                .scaledFont(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, AppShellTokens.paddingXS)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(runningCount > 0 ? Color.green.opacity(0.5) : Color.secondary.opacity(0.2))
                                )
                                .foregroundStyle(.white)
                        }
                    }
                    .foregroundStyle(infoMode == mode ? Color.primary : Color.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall, style: .continuous)
                            .fill(infoMode == mode ? Color.primary.opacity(0.08) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if infoMode == .channel {
                Text(currentChannelLabel)
                    .scaledFont(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func iconName(for mode: InfoMode) -> String {
        switch mode {
        case .channel: return "bubble.left.and.bubble.right"
        case .runs: return "play.rectangle"
        }
    }

    private var runningCount: Int {
        runs.reduce(0) { acc, r in
            switch r.status {
            case .starting, .running: return acc + 1
            default: return acc
            }
        }
    }

    /// Resolve the session currently driving the channel pane. If a
    /// terminal selection points at a real session in this project we
    /// scope to it; otherwise we aggregate every Claude descendant
    /// (project-wide feed).
    private var focusedSession: TerminalSession? {
        guard case .terminal(let token) = selection,
              let uuid = UUID(uuidString: token) else { return nil }
        return findSession(uuid, in: root.children)
    }

    private func findSession(_ id: UUID, in list: [TerminalSession]) -> TerminalSession? {
        for s in list {
            if s.id == id { return s }
            if let hit = findSession(id, in: s.children) { return hit }
        }
        return nil
    }

    /// Walk the project's Claude descendants. Used to aggregate the
    /// channel feed across all agents when no specific session is
    /// selected.
    private var claudeAgents: [TerminalSession] {
        var out: [TerminalSession] = []
        func walk(_ list: [TerminalSession]) {
            for s in list {
                if s.isClaudeTerminal { out.append(s) }
                walk(s.children)
            }
        }
        walk(root.children)
        return out
    }

    private var currentChannelLabel: String {
        if let session = focusedSession {
            return "\(session.displayTitle) \u{00B7} inter-agent"
        }
        return "project \u{00B7} inter-agent"
    }

    // MARK: Channel

    private var channelPane: some View {
        VStack(spacing: 0) {
            ScrollView {
                // Lazy: a busy channel's history grows without bound.
                LazyVStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
                    let messages = currentMessages
                    if messages.isEmpty {
                        emptyChannelHint
                    } else {
                        ForEach(messages, id: \.id) { msg in
                            ChannelLineRow(message: msg)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: focusedSession?.id, initial: true) { _, _ in
            markCurrentChannelRead()
        }
    }

    private var emptyChannelHint: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
            Text("No channel traffic yet")
                .scaledFont(.system(size: 11, weight: .medium))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text("Channel shows inter-agent messages \u{2014} `send_message`, `send_agent_message`, task results. To talk to an agent yourself, type into its terminal in the work area above.")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.tertiaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Channel messages for the current selection: the focused session's
    /// transcript when one is selected, or the project-wide feed (every
    /// Claude descendant's transcript merged, de-duped by id, sorted by
    /// timestamp) when nothing is selected.
    private var currentMessages: [ChannelMessage] {
        if let session = focusedSession {
            return broker.transcript(for: session.id)
        }
        var seen = Set<String>()
        var merged: [ChannelMessage] = []
        for agent in claudeAgents {
            for msg in broker.transcript(for: agent.id) where seen.insert(msg.id).inserted {
                merged.append(msg)
            }
        }
        merged.sort { $0.timestamp < $1.timestamp }
        return merged
    }

    private func markCurrentChannelRead() {
        if let session = focusedSession {
            // Mark-read is a write to a @Published property; defer off
            // the render path (CLAUDE.md "Render-cycle safety").
            let id = session.id
            Task { @MainActor in
                broker.markRead(for: id)
            }
        }
    }

    // MARK: Channel line

    /// One row in the channel pane. Owns its own `isExpanded` so per-row
    /// expansion survives parent re-renders (identity keyed by `msg.id`
    /// via the enclosing `ForEach`). Click anywhere on the row to toggle.
    private struct ChannelLineRow: View {
        let message: ChannelMessage
        @State private var isExpanded = false

        var body: some View {
            HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
                Text(message.from)
                    .scaledFont(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(width: 90, alignment: .leading)
                Text(message.content)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(isExpanded ? nil : 3)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: isExpanded)
                    .textSelection(.enabled)
                Spacer()
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .onTapGesture {
                isExpanded.toggle()
            }
        }
    }

    // MARK: Run Sessions

    private var runSessionsPane: some View {
        HStack(spacing: 0) {
            sessionsList
                .frame(width: 220)
                .background(Color.primary.opacity(0.03), in: Rectangle())
            Divider()
            sessionOutput
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sessionsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if runs.isEmpty {
                    Text("No active runs")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .padding(10)
                }
                ForEach(runs) { run in
                    RunSessionRow(
                        run: run,
                        isFocused: focusedRunID == run.id,
                        projectPath: projectPath,
                        onFocus: { focusedRunID = run.id },
                        onAction: onAction
                    )
                }
            }
            .padding(.vertical, AppShellTokens.paddingS)
        }
    }

    private var sessionOutput: some View {
        Group {
            if let id = focusedRunID, let run = runs.first(where: { $0.id == id }) {
                RunSessionOutputView(run: run)
            } else {
                Text(runs.isEmpty ? "No active runs" : "Select a session")
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

}

/// One row in the run-sessions list. Observes a real
/// `OrchestratorCore.RunSession` so status transitions
/// (starting → running → exitedZero/NonZero) re-render just this row.
struct RunSessionRow: View {
    @ObservedObject var run: RunSession
    let isFocused: Bool
    let projectPath: String?
    let onFocus: () -> Void
    let onAction: (String) -> Void
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var configStore: RunConfigStore

    var body: some View {
        // Bare HStack (NOT wrapped in an outer Button): a SwiftUI Button
        // ancestor on macOS swallows clicks on nested Buttons, which was why
        // the inline Stop / Start glyphs did nothing. `onTapGesture` on the
        // HStack handles row-focus while leaving the inner Buttons free to
        // receive their own clicks.
        HStack(spacing: AppShellTokens.paddingS) {
            statusDot
            VStack(alignment: .leading, spacing: 1) {
                Text(run.configName)
                    .scaledFont(.system(size: 12, weight: isFocused ? .semibold : .regular, design: .monospaced))
                Text(run.checkoutPath.map { "\(statusLabel) · \(($0 as NSString).lastPathComponent)" } ?? statusLabel)
                    .scaledFont(.system(size: 10))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer()
            if isLive {
                stopButton
                restartButton
            } else {
                startButton
                if hasExited {
                    restartButton
                }
            }
            dismissButton
        }
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                .fill(isFocused ? Color.primary.opacity(0.10) : Color.clear)
        )
        .padding(.horizontal, AppShellTokens.paddingXS)
        .contentShape(Rectangle())
        .onTapGesture { onFocus() }
        .contextMenu {
            if isLive {
                Button("Stop") { stop() }
                Button("Restart") { restart() }
            } else {
                Button("Start") { start() }
                if hasExited {
                    Button("Restart") { restart() }
                }
            }
            Divider()
            Button("Dismiss", role: .destructive) { dismiss() }
        }
    }

    private var hasExited: Bool {
        switch run.status {
        case .exitedZero, .exitedNonZero: return true
        default: return false
        }
    }

    private var isLive: Bool {
        switch run.status {
        case .starting, .running: return true
        default: return false
        }
    }

    private var statusDot: some View {
        Circle()
            .fill(statusColor)
            .frame(width: 7, height: 7)
    }

    private var statusColor: Color {
        switch run.status {
        case .idle: return Color.secondary.opacity(0.5)
        case .starting: return .yellow
        case .running: return .green
        case .exitedZero: return Color.secondary.opacity(0.7)
        case .exitedNonZero: return .red
        }
    }

    private var statusLabel: String {
        switch run.status {
        case .idle: return "Idle"
        case .starting: return "Starting\u{2026}"
        case .running: return "Running"
        case .exitedZero: return "Exited 0"
        case .exitedNonZero(let code): return "Exited \(code)"
        }
    }

    private var startButton: some View {
        Button {
            start()
        } label: {
            Image(systemName: "play.fill")
                .scaledFont(.system(size: 10))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .help("Start")
    }

    private var stopButton: some View {
        Button {
            stop()
        } label: {
            Image(systemName: "stop.fill")
                .scaledFont(.system(size: 10))
                .foregroundStyle(.red)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .help("Stop")
    }

    private var restartButton: some View {
        Button {
            restart()
        } label: {
            Image(systemName: "arrow.clockwise")
                .scaledFont(.system(size: 10))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .help("Restart")
    }

    private var dismissButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .scaledFont(.system(size: 9))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .help("Dismiss")
    }

    private func start() {
        guard let path = projectPath,
              let cfg = try? configStore.read(projectRoot: path, name: run.configName) else { return }
        _ = try? store.startRun(projectRoot: path, config: cfg, checkout: run.checkoutPath)
        onAction("Start \(run.configName)")
    }

    private func stop() {
        store.stopRun(projectRoot: run.projectRoot, configName: run.configName, checkout: run.checkoutPath)
        onAction("Stop \(run.configName)")
    }

    private func restart() {
        guard let cfg = try? configStore.read(projectRoot: run.projectRoot, name: run.configName) else { return }
        store.restartRun(projectRoot: run.projectRoot, config: cfg, checkout: run.checkoutPath)
        onAction("Restart \(run.configName)")
    }

    private func dismiss() {
        store.dismissRun(projectRoot: run.projectRoot, configName: run.configName, checkout: run.checkoutPath)
        onAction("Dismiss \(run.configName)")
    }
}

/// Tail view of a focused `RunSession`'s PTY scrollback. Polls
/// `tailLines` every second while the run is live so the output keeps
/// flowing without wiring a SwiftTerm view (which would auto-resume
/// the PTY and we want a read-only surface here).
struct RunSessionOutputView: View {
    @ObservedObject var run: RunSession
    @State private var lines: [String] = []
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        // The whole log is ONE `Text` so a drag selection
                        // spans lines. SwiftUI's `.textSelection` does not
                        // cross sibling `Text` views — a `ForEach` of
                        // per-line `Text`s only ever selects one line at a
                        // time. Per-line error/ready coloring is preserved
                        // by carrying it as `AttributedString` run
                        // attributes inside that single `Text`.
                        Text(attributedLog)
                            .scaledFont(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(10)
                }
                .onChange(of: lines.count) { _, _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
        .onAppear { startPolling() }
        .onDisappear { pollTask?.cancel() }
        .onChange(of: run.id) { _, _ in
            lines = []
            startPolling()
        }
    }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Text(run.configName)
                .scaledFont(.system(size: 11, weight: .semibold, design: .monospaced))
            Text("\u{00B7}").foregroundStyle(AppShellTokens.tertiaryInk)
            Text(statusLabel)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
            PortChipStrip(run: run)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, AppShellTokens.paddingXS)
        .background(Color.primary.opacity(0.03), in: Rectangle())
        .overlay(Divider(), alignment: .bottom)
    }

    private var statusLabel: String {
        switch run.status {
        case .idle: return "Idle"
        case .starting: return "Starting\u{2026}"
        case .running: return "Running"
        case .exitedZero: return "Exited 0"
        case .exitedNonZero(let code): return "Exited \(code)"
        }
    }

    private func colorFor(line: String) -> Color {
        let lower = line.lowercased()
        if lower.contains("error") || lower.contains("fail") { return .red }
        if line.contains("\u{2713}") || lower.contains("ready") || lower.contains("complete") {
            return .green
        }
        return .primary
    }

    /// The full scrollback as one `AttributedString`, with each line's
    /// error/ready color applied as a run attribute. Rendering this in a
    /// single `Text` is what makes a drag select across line boundaries.
    private var attributedLog: AttributedString {
        var result = AttributedString()
        for (idx, line) in lines.enumerated() {
            var segment = AttributedString(line)
            segment.foregroundColor = colorFor(line: line)
            result += segment
            if idx != lines.count - 1 {
                result += AttributedString("\n")
            }
        }
        return result
    }

    private func startPolling() {
        pollTask?.cancel()
        // Capture the run so the closure doesn't escape `self` across
        // the actor boundary (RunSession is @MainActor isolated).
        let runRef = run
        pollTask = Task { @MainActor in
            // Tail once immediately so the view isn't blank for 1s.
            lines = runRef.tailLines(500)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                let next = runRef.tailLines(500)
                if next != lines {
                    lines = next
                }
            }
        }
    }
}

