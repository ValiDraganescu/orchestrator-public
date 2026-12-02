import Foundation
import OrchestratorProjectDocs

/// A month of knowledge base use for the Analytics page's tests and render check: 15 documents
/// (one with a very long title, five never opened), 13 agents (long names, some that edited
/// without reading, one of those launched with the index), 16 queries (some found nothing, some
/// by Grep). Deterministic: the same `now` gives the same events.
struct KnowledgeAnalyticsFixture {
    struct Call {
        var session: UUID
        var agent: String
        var at: Date
        var isCodeEdit: Bool
    }

    static let documents: [(slug: String, title: String, area: String)] = [
        ("make-install-and-signing", "What make install does, step by step", "tooling"),
        ("state-json-migrations", "Changing a persisted field in state.json", "persistence"),
        ("render-cycle-crashes", "Render-cycle crashes and how to avoid each", "ui"),
        ("terminal-view-ownership", "Who owns a terminal view", "terminals"),
        ("liquid-glass-rules", "Glass chrome: where it goes and where it never does", "ui"),
        ("control-socket-commands", "Adding a control-socket command and its MCP tool", "control-plane"),
        ("docs-auto-commit", "When and how the docs folder is committed", "project-docs"),
        ("worktree-spawn", "How an agent worktree is created and seeded", "worktrees"),
        ("minimum-size-boundary", "Why a hosting view's minimum never measures its content, and what happens to every tab of the window when one of them forgets (the 900pt rule, with the three incidents that led to it)", "ui"),
        ("pr-review-worktree", "Pull request review: the worktree, the brief and the proof tests", "pull-requests"),
        ("lab-app-namespace", "Orchestrator Lab and the App Support namespace", "tooling"),
        ("swiftterm-patches", "The patches we carry on vendored SwiftTerm", "terminals"),
        ("phone-link-pairing", "Pairing the iPhone over TLS-PSK", "phone-link"),
        ("play-ledger", "The play ledger and why agents never trade live", "kraken"),
        ("env-sets-keychain", "Env sets: what is in the Keychain and what is in state.json", "persistence"),
    ]
    /// The documents nobody opens.
    static let neverOpened: Set<String> = ["lab-app-namespace", "swiftterm-patches", "phone-link-pairing", "play-ledger", "env-sets-keychain"]

    private static let agentNames = [
        "tests", "kb-usage-page", "worker-kb-analytics-recording-and-hook-relay-second-pass-after-review", "reviewer",
        "docs", "fix-flaky-persistence-tests", "supervisor", "pr-412", "glass-toolbar", "weather-paintings-redo-the-storm-versions-at-2k",
        "db agent", "lab seed", "scratch",
    ]
    /// A query, what the tool returned for it (nil: a Grep), by slug.
    private static let queries: [(text: String, hits: [String]?)] = [
        ("state.json migration", ["state-json-migrations", "env-sets-keychain"]),
        ("make install", ["make-install-and-signing", "lab-app-namespace"]),
        ("render cycle", ["render-cycle-crashes", "minimum-size-boundary"]),
        ("terminal view", ["terminal-view-ownership"]),
        ("glass", ["liquid-glass-rules"]),
        ("control socket", ["control-socket-commands"]),
        ("worktree", ["worktree-spawn", "pr-review-worktree"]),
        ("retry limits", []),
        ("notarization", []),
        ("how do I add a tab to the dock and keep the window at 900pt when the sidebar is open", []),
        ("sqlite wal checkpoint", []),
        ("dictation model", []),
        ("MinimumSizeBoundary", nil),
        ("docs_kb_new|docs_check", nil),
        ("auto-commit", ["docs-auto-commit"]),
        ("pull request", ["pr-review-worktree"]),
    ]

    let project: UUID
    let now: Date
    private(set) var events: [KnowledgeUsageEvent] = []
    private(set) var calls: [Call] = []

    /// What `KnowledgeUsageReport.make` takes for the agents: the calls added up per terminal.
    var agents: [AgentWorkRecord] {
        var records: [UUID: AgentWorkRecord] = [:]
        for call in calls.sorted(by: { $0.at < $1.at }) {
            var record = records[call.session] ?? AgentWorkRecord(project: project, session: call.session, agent: call.agent,
                                                                  firstSeen: call.at, lastSeen: call.at, toolCalls: 0, codeEdits: 0, firstCodeEditAt: nil)
            record.lastSeen = call.at
            record.toolCalls += 1
            if call.isCodeEdit {
                record.codeEdits += 1
                if record.firstCodeEditAt == nil { record.firstCodeEditAt = call.at }
            }
            records[call.session] = record
        }
        return records.values.sorted { $0.lastSeen > $1.lastSeen }
    }

    init(project: UUID, now: Date) {
        self.project = project
        self.now = now
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(max(bound, 1)))
        }
        let opened = Self.documents.map(\.slug).filter { !Self.neverOpened.contains($0) }
        for (index, name) in Self.agentNames.enumerated() {
            let session = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index + 1)) ?? UUID()
            // Agents 3, 6 and 9 edit before reading (9 was launched with the index); 4 and 11 never edit code.
            let editsFirst = [3, 6, 9].contains(index), neverEdits = [4, 11].contains(index)
            let hasIndex = index % 3 != 0 || index == 9
            let started = now.addingTimeInterval(-(29 - Double(index) * 2.4) * 86400 - 3600 * Double(2 + next(6)))
            let ends = min(now.addingTimeInterval(-60 * Double(5 + next(300))), started.addingTimeInterval(86400 * Double(2 + next(5)) + 3600 * Double(next(20))))
            var clock = started
            func tick(_ seconds: Double) -> Date {
                clock = min(ends, clock.addingTimeInterval(seconds))
                return clock
            }
            func call(_ at: Date, edit: Bool = false) { calls.append(Call(session: session, agent: name, at: at, isCodeEdit: edit)) }
            func event(_ kind: KnowledgeUsageEvent.Kind, _ source: KnowledgeUsageEvent.Source, at: Date, slug: String? = nil,
                       query: String? = nil, hits: [String] = [], hitCount: Int? = nil) {
                events.append(KnowledgeUsageEvent(at: at, project: project, session: session, agent: name, kind: kind, source: source,
                                                  slug: slug, query: query, hits: hits, hitCount: hitCount))
                if kind != .index { call(at) }
            }
            func read() {
                let query = Self.queries[next(Self.queries.count)]
                let at = tick(Double(60 + next(3000)))
                if let hits = query.hits {
                    event(.search, .tool, at: at, query: query.text, hits: hits, hitCount: hits.count)
                    if let slug = hits.first, !Self.neverOpened.contains(slug) { event(.open, .tool, at: tick(Double(20 + next(200))), slug: slug) }
                } else {
                    event(.search, .file, at: at, query: query.text)
                    event(.open, .file, at: tick(Double(20 + next(200))), slug: opened[next(opened.count)])
                }
                for _ in 0..<next(3) { event(.open, next(2) == 0 ? .tool : .file, at: tick(Double(30 + next(4000))), slug: opened[next(min(opened.count, 4 + next(6)))]) }
            }
            if hasIndex { event(.index, .launch, at: started.addingTimeInterval(-30), hitCount: Self.documents.count) }
            call(tick(5))
            if !editsFirst { read() }
            if !neverEdits { for _ in 0..<(3 + next(20)) { call(tick(Double(30 + next(1200))), edit: true) } }
            let span = ends.timeIntervalSince(clock)
            for _ in 0..<(3 + next(7)) {
                clock = clock.addingTimeInterval(span / 10)
                read()
                if !neverEdits, next(2) == 0 { call(tick(120), edit: true) }
            }
            if index % 4 == 1 { event(.write, .file, at: tick(300), slug: opened[next(opened.count)]) }
        }
    }
}
