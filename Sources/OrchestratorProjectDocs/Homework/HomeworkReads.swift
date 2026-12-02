import Foundation
import OrchestratorCore
import os

/// What an agent terminal has read in its conversation: files (real paths) and knowledge
/// documents (slugs). Feature `homework-check`, D4 / D5 / D14 of its `decisions.md`.
public struct HomeworkReadList: Equatable, Sendable, Codable {
    public var files: Set<String>
    public var knowledge: Set<String>
    /// What a nudge already named in this conversation (D9: each item once per session),
    /// read or not: files as real paths, knowledge documents as slugs. Kept and cleared with
    /// the read list.
    public var nudgedFiles: Set<String>
    public var nudgedKnowledge: Set<String>

    public init(files: Set<String> = [], knowledge: Set<String> = [],
                nudgedFiles: Set<String> = [], nudgedKnowledge: Set<String> = []) {
        self.files = files
        self.knowledge = knowledge
        self.nudgedFiles = nudgedFiles
        self.nudgedKnowledge = nudgedKnowledge
    }

    private enum CodingKeys: String, CodingKey { case files, knowledge, nudgedFiles = "nudged_files", nudgedKnowledge = "nudged_knowledge" }

    /// A file written before the nudged sets existed has none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        files = try container.decodeIfPresent(Set<String>.self, forKey: .files) ?? []
        knowledge = try container.decodeIfPresent(Set<String>.self, forKey: .knowledge) ?? []
        nudgedFiles = try container.decodeIfPresent(Set<String>.self, forKey: .nudgedFiles) ?? []
        nudgedKnowledge = try container.decodeIfPresent(Set<String>.self, forKey: .nudgedKnowledge) ?? []
    }

    /// Sorted, so the file on disk is stable and readable.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(files.sorted(), forKey: .files)
        try container.encode(knowledge.sorted(), forKey: .knowledge)
        if !nudgedFiles.isEmpty { try container.encode(nudgedFiles.sorted(), forKey: .nudgedFiles) }
        if !nudgedKnowledge.isEmpty { try container.encode(nudgedKnowledge.sorted(), forKey: .nudgedKnowledge) }
    }
}

/// The app's read lists, one per agent terminal, kept across compaction and app restarts in
/// `<App Support>/homework/<project id>/<terminal id>.json` and cleared when the conversation
/// starts over (`started(…source:)`) or the terminal goes (`removed`). A list cleared with
/// nudges in it first hands itself to the recorder, which stores on each of those nudges what
/// was read after it (`read_after`): the answer of an ended conversation stays as it was.
///
/// Like `KnowledgeUsageRecorder`, every call but `reads` takes a lock, appends to an array and
/// returns: the caller (main, once per tool call) never parses a Bash command, resolves a path
/// or touches the disk. The serial queue does that 5 s after the first pending item, on
/// `flush()` and before `reads` answers, and then writes the lists that changed. Nothing
/// arrives, nothing runs. A relayed Bash command is parsed and dropped: only the resolved
/// paths are kept, and nothing is logged.
public final class HomeworkReads: @unchecked Sendable {
    private enum Pending {
        case tool(AgentToolUse, docs: URL?)
        case opened(Key, slug: String)
        case nudged(Key, files: [String], knowledge: [String])
        case started(Key, clears: Bool, at: Date)
        case forked(from: Key, to: Key)
        case removed(Key, at: Date)
    }

    private struct Key: Hashable {
        let project: UUID
        let terminal: UUID
    }

    /// The SessionStart sources that start a conversation over: Claude Code's `startup` (a
    /// fresh launch) and `clear`, Grok Build's `new` (a fresh launch, `/new`, `/clear`).
    /// Claude's `resume` / `compact` and Grok's `load` keep the list.
    public static let clearingSources: Set<String> = ["startup", "clear", "new"]

    private static let log = Logger(subsystem: "com.orchestrator.project-docs", category: "homework")

    private let directory: URL
    /// Where an ended conversation's nudges are settled; nil when nothing is recorded.
    private let usage: KnowledgeUsageRecorder?
    /// Pending items are stored this long after the first one.
    private let interval: TimeInterval = 5
    private let queue = DispatchQueue(label: "com.orchestrator.homework-reads", qos: .utility)

    // Under `lock`, never held across I/O (see `KnowledgeUsageRecorder`).
    private let lock = OSAllocatedUnfairLock()
    private var pending: [Pending] = []
    private var generation = 0
    private var armed = false

    // On `queue` only.
    private var lists: [Key: HomeworkReadList] = [:]
    private var dirty: Set<Key> = []
    /// Forks whose first SessionStart is still to come: whatever its source, it keeps the
    /// copied list (a fork resumes its source's conversation).
    private var forksStarting: Set<Key> = []
    private var loggedFailure = false

    /// `<App Support>/homework`.
    public static func defaultDirectory() -> URL {
        Persistence.stateDirectory.appendingPathComponent("homework", isDirectory: true)
    }

    public init(directory: URL, usage: KnowledgeUsageRecorder?) {
        self.directory = directory
        self.usage = usage
    }

    // MARK: Recording (any thread; enqueue only)

    /// One finished tool call of an agent terminal. `docs`: the project's docs folder (for the
    /// knowledge documents), nil when its docs are not set up.
    public func toolUsed(_ use: AgentToolUse, docs: URL?) {
        enqueue(.tool(use, docs: docs))
    }

    /// `docs_kb_show` opened a document.
    public func opened(project: UUID, terminal: UUID, slug: String) {
        enqueue(.opened(Key(project: project, terminal: terminal), slug: slug))
    }

    /// An agent's SessionStart hook. Clears the list when `source` starts the conversation
    /// over (`clearingSources`); any other source, or none, keeps it.
    public func started(project: UUID, terminal: UUID, source: String?) {
        enqueue(.started(Key(project: project, terminal: terminal), clears: source.map(Self.clearingSources.contains) ?? false, at: Date()))
    }

    /// A nudge named these (files as real paths, documents as slugs): they are not named again
    /// in this conversation (D9).
    public func nudged(project: UUID, terminal: UUID, files: [String], knowledge: [String]) {
        guard !files.isEmpty || !knowledge.isEmpty else { return }
        enqueue(.nudged(Key(project: project, terminal: terminal), files: files, knowledge: knowledge))
    }

    /// `fork` was forked from `source` and carries its conversation: it starts with a copy of
    /// the source's list and nudged set, which its first SessionStart keeps.
    public func forked(project: UUID, source: UUID, fork: UUID) {
        enqueue(.forked(from: Key(project: project, terminal: source), to: Key(project: project, terminal: fork)))
    }

    /// The terminal was closed: its list and its file go.
    public func removed(project: UUID, terminal: UUID) {
        enqueue(.removed(Key(project: project, terminal: terminal), at: Date()))
    }

    private func enqueue(_ item: Pending) {
        lock.lock()
        pending.append(item)
        let arm = !armed
        armed = true
        let batch = generation
        lock.unlock()
        guard arm else { return }
        queue.asyncAfter(deadline: .now() + interval) { [weak self] in
            self?.store(timerOf: batch)
        }
    }

    // MARK: Reading

    /// What `terminal` has read in its conversation, everything recorded so far included.
    /// Answers on the store's queue, never the caller's thread.
    public func reads(project: UUID, terminal: UUID) async -> HomeworkReadList {
        await withCheckedContinuation { continuation in
            queue.async {
                self.store(timerOf: nil)
                continuation.resume(returning: self.list(Key(project: project, terminal: terminal)))
            }
        }
    }

    /// Writes everything recorded so far (before quit).
    public func flush() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.store(timerOf: nil)
                continuation.resume()
            }
        }
    }

    // MARK: Storing (on `queue`)

    private func store(timerOf batch: Int?) {
        lock.lock()
        if let batch, batch != generation {
            lock.unlock()
            return
        }
        let items = pending
        pending = []
        generation += 1
        armed = false
        lock.unlock()

        for item in items {
            switch item {
            case .tool(let use, let docs):
                let found = HomeworkReadParser.reads(use, docs: docs)
                guard !found.files.isEmpty || !found.knowledge.isEmpty else { continue }
                let key = Key(project: use.project, terminal: use.session)
                var list = list(key)
                list.files.formUnion(found.files)
                list.knowledge.formUnion(found.knowledge)
                update(key, list)
            case .opened(let key, let slug):
                var list = list(key)
                list.knowledge.insert(slug)
                update(key, list)
            case .nudged(let key, let files, let knowledge):
                var list = list(key)
                list.nudgedFiles.formUnion(files)
                list.nudgedKnowledge.formUnion(knowledge)
                update(key, list)
            case .started(let key, let clears, let at):
                if forksStarting.remove(key) != nil || !clears { continue }
                settle(key, at: at)
                lists[key] = HomeworkReadList()
                dirty.remove(key)
                delete(key)
            case .forked(let source, let fork):
                forksStarting.insert(fork)
                lists[fork] = list(source)
                dirty.insert(fork)
            case .removed(let key, let at):
                settle(key, at: at)
                lists[key] = nil
                dirty.remove(key)
                forksStarting.remove(key)
                delete(key)
            }
        }
        for key in dirty { write(key) }
        dirty = []
    }

    /// The conversation of `key` ended at `at`: its nudges keep what its list holds now.
    private func settle(_ key: Key, at: Date) {
        guard let usage else { return }
        let list = list(key)
        guard !list.nudgedFiles.isEmpty || !list.nudgedKnowledge.isEmpty else { return }
        usage.settleNudges(HomeworkNudgeSettle(project: key.project, session: key.terminal, before: at, reads: list))
    }

    private func update(_ key: Key, _ list: HomeworkReadList) {
        guard lists[key] != list else { return }
        lists[key] = list
        dirty.insert(key)
    }

    /// The terminal's list, read from disk the first time it is asked for in this run.
    private func list(_ key: Key) -> HomeworkReadList {
        if let list = lists[key] { return list }
        var list = HomeworkReadList()
        if let data = try? Data(contentsOf: url(key)) {
            do {
                list = try JSONDecoder().decode(HomeworkReadList.self, from: data)
            } catch {
                logOnce("read", error)
            }
        }
        lists[key] = list
        return list
    }

    private func url(_ key: Key) -> URL {
        directory.appendingPathComponent(key.project.uuidString, isDirectory: true)
            .appendingPathComponent(key.terminal.uuidString + ".json")
    }

    private func write(_ key: Key) {
        guard let list = lists[key] else { return }
        let file = url(key)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            try encoder.encode(list).write(to: file, options: .atomic)
        } catch {
            logOnce("write", error)
        }
    }

    private func delete(_ key: Key) {
        try? FileManager.default.removeItem(at: url(key))
    }

    private func logOnce(_ what: String, _ error: Error) {
        guard !loggedFailure else { return }
        loggedFailure = true
        Self.log.error("homework reads \(what, privacy: .public) failed; later failures are not logged: \(error.localizedDescription, privacy: .public)")
    }
}
