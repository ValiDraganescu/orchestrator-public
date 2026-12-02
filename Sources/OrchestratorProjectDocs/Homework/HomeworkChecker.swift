import Foundation
import OrchestratorCore

/// The homework check (feature `homework-check`, D2, D6, D7, D9, D10, D14 of its
/// `decisions.md`): is this terminal checked, what did it (or the user) talk about, what of
/// that has it not read and not been nudged about, and the nudge that says so.
///
/// One per app (`ProjectDocsWiring.homework`). `check` runs off main, one check at a time per
/// project, so a terminal's nudged set and docs snapshot never race. An Off or unchecked
/// terminal is answered from the owners file and `feature.md` alone; the mentions are looked
/// for only when it is on, within `HomeworkMentions.budget` (300 ms) of the check's start.
public final class HomeworkChecker: @unchecked Sendable {
    /// What one check found: the nudge's text and what it named, or nothing to say.
    struct Outcome: Equatable, Sendable {
        var text: String
        var named: [HomeworkNudge.Item]
        var feature: String?
        var phase: String?
    }

    private let reads: HomeworkReads
    private let owners = FeatureOwners()
    private let fileCache = HomeworkFileCache()
    private let usage: KnowledgeUsageRecorder?
    private let budget = HomeworkMentions.budget

    private let lock = NSLock()
    private var lanes: [UUID: Task<Void, Never>] = [:]
    // On a project's lane only.
    private let docsText = HomeworkDocsText()

    public init(reads: HomeworkReads, usage: KnowledgeUsageRecorder? = nil) {
        self.reads = reads
        self.usage = usage
    }

    /// The nudge for `call`, nil for nothing to say. Logs every nudge (`kb-analytics.sqlite`)
    /// and marks what it named, so it is not named again in this conversation.
    public func check(_ call: HomeworkCheckCall) async -> String? {
        await onLane(call.project) { await self.run(call) }?.text
    }

    /// Runs `work` after every earlier check of the project.
    private func onLane<T: Sendable>(_ project: UUID, _ work: @escaping @Sendable () async -> T) async -> T {
        let task: Task<T, Never> = lock.withLock {
            let previous = lanes[project]
            let task = Task { () -> T in
                await previous?.value
                return await work()
            }
            lanes[project] = Task { _ = await task.value }
            return task
        }
        return await task.value
    }

    func run(_ call: HomeworkCheckCall) async -> Outcome? {
        let started = DispatchTime.now().uptimeNanoseconds
        let docs = call.docs.map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard case .on(let feature, let phase) = HomeworkPhase.state(
            override: call.override, project: call.project, terminal: call.terminal, owners: owners, docs: docs) else { return nil }

        let text = turnText(call, feature: feature, docs: docs)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let root = Self.checkoutRoot(of: call.cwd) else { return nil }

        let files = await fileCache.files(for: root)
        let knowledge = docs.map { KnowledgeBase(docs: $0).documents() } ?? []
        let spent = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        let found = await HomeworkMentions.find(in: text, files: files, knowledge: knowledge, budget: max(0.05, budget - spent))

        let list = await reads.reads(project: call.project, terminal: call.terminal)
        var items: [HomeworkNudge.Item] = []
        var realPaths: [String: String] = [:]
        for mention in found.mentions {
            switch mention.target {
            case .file(let path):
                let real = files.realRoot + "/" + path
                guard !list.files.contains(real), !list.nudgedFiles.contains(real) else { continue }
                realPaths[path] = real
                items.append(HomeworkNudge.Item(kind: .file, name: path, mention: mention.kind, words: mention.words))
            case .knowledge(let slug):
                guard !list.knowledge.contains(slug), !list.nudgedKnowledge.contains(slug) else { continue }
                items.append(HomeworkNudge.Item(kind: .knowledge, name: slug, mention: mention.kind, words: mention.words))
            }
        }
        guard !items.isEmpty else { return nil }

        let nudge = HomeworkNudge.text(items: items, trigger: call.trigger, feature: feature, phase: phase)
        let namedFiles = nudge.named.filter { $0.kind == .file }.compactMap { realPaths[$0.name] }
        let namedKnowledge = nudge.named.filter { $0.kind == .knowledge }.map(\.name)
        reads.nudged(project: call.project, terminal: call.terminal, files: namedFiles, knowledge: namedKnowledge)
        usage?.recordNudge(HomeworkNudgeRecord(
            project: call.project, session: call.terminal, agent: call.agentName, feature: feature,
            engine: call.engine.rawValue, trigger: call.trigger.rawValue,
            items: nudge.named.map { item in
                HomeworkNudgeRecord.Item(kind: item.kind, name: item.name, realPath: realPaths[item.name],
                                         words: item.words.prefix(3).map { String($0.prefix(80)) })
            },
            excerpt: text.trimmingCharacters(in: .whitespacesAndNewlines)
        ))
        return Outcome(text: nudge.text, named: nudge.named, feature: feature, phase: phase)
    }

    /// The text to check (D7): at Stop, every assistant text of the turn (Claude, from its
    /// transcript; Grok, its last message) plus what the agent wrote in its feature's docs
    /// files; for a prompt or a comment, its text.
    private func turnText(_ call: HomeworkCheckCall, feature: String?, docs: URL?) -> String {
        guard call.trigger == .answer else {
            if let feature, let docs { _ = docsText.newText(terminal: call.terminal, feature: feature, folder: Self.folder(feature, docs)) }
            return call.text ?? ""
        }
        var parts: [String] = []
        var written: [(path: String, text: String)] = []
        if call.engine == .claude, let path = call.transcriptPath,
           HomeworkTurnText.isAllowed(path, configDirs: call.claudeConfigDirs),
           let turn = HomeworkTurnText.read(path: path) {
            // The transcript gives the turn's earlier texts. Its last one may not be written
            // yet when the Stop hook starts (about 100 ms later in the TUI, spike §2): the
            // payload's `last_assistant_message` is the last one, whole.
            parts = turn.texts
            written = turn.written
        }
        if let text = call.text, parts.last != text { parts.append(text) }
        if let feature, let docs {
            let folder = Self.folder(feature, docs)
            let docsFiles = Set(HomeworkDocsText.files(of: folder))
            for edit in written where docsFiles.contains(KnowledgeUsageClassifier.Resolver.realPath(edit.path)) {
                parts.append(edit.text)
            }
            parts.append(docsText.newText(terminal: call.terminal, feature: feature, folder: folder))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func folder(_ feature: String, _ docs: URL) -> URL {
        FeatureCatalog(docs: docs).featuresFolder.appendingPathComponent(feature, isDirectory: true)
    }

    /// The checkout `cwd` is in: the nearest folder up with a `.git` (a folder, or a worktree's
    /// file). No git process.
    static func checkoutRoot(of cwd: String) -> String? {
        var dir = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { return dir.path }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { return nil }
            dir = parent
        }
    }
}
