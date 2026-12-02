import Foundation

/// Watches each Claude session's transcript jsonl for `/rename` and mirrors
/// the new name back into the Orchestrator sidebar.
///
/// Claude Code has **no rename-specific hook**, but `/rename` (and `claude -n`
/// at startup) writes a record into the session transcript synchronously:
///
///     {"type":"custom-title","customTitle":"git-explore","sessionId":"<uuid>"}
///
/// appended to `~/.claude/projects/<encoded-cwd>/<session-id>.jsonl`. The
/// record is re-appended at each checkpoint, so the LAST `custom-title` line
/// is always the current title. We tail the file with a `DispatchSource`
/// vnode watch — the same idiom `TerminalStore`'s `state.json` watcher uses —
/// and hand the latest title to a callback.
///
/// One watch per Claude terminal, keyed by terminal UUID. Re-arming for the
/// same terminal (e.g. its `claudeSessionID` changed) replaces the prior
/// watch. The transcript is written with plain appends (not atomic rename),
/// so unlike the `state.json` watcher we don't normally need to reopen the fd
/// — but we still handle `.delete | .rename | .revoke` defensively in case a
/// future Claude version rotates the file.
@MainActor
public final class ClaudeTitleWatcher {
    /// Per-terminal watch handle. `path` is retained so a re-arm with the
    /// same (terminal, path) is a cheap no-op instead of a teardown+rebuild.
    private struct Watch {
        let path: String
        let source: any DispatchSourceFileSystemObject
        var debounce: Task<Void, Never>?
        /// Identity of this arm, so a read that finishes after a re-arm or
        /// unwatch is discarded instead of applied to the new watch.
        let generation = UUID()
        /// File size at the last scan (0 = never scanned, so the first scan
        /// covers the whole file). Reads pick up from here, so a write costs what was appended,
        /// not the whole transcript (they reach hundreds of MB).
        var offset: UInt64 = 0
        /// A read is running off-main; `dirty` asks for one more after it.
        var reading = false
        var dirty = false
    }

    private var watches: [UUID: Watch] = [:]

    /// Terminals whose transcript file didn't exist yet at arm time. The
    /// `SessionStart` hook (which drives arming) races Claude's first write
    /// of the transcript jsonl — the hook can fire, and the socket round-trip
    /// reach us, before the file exists on disk. Rather than silently giving
    /// up (which left renames unmirrored in any project that lost the race),
    /// we retry arming on a short timer until the file appears or we exhaust
    /// the attempt budget. Keyed by terminal id → the retry task.
    private var pendingArms: [UUID: (path: String, task: Task<Void, Never>)] = [:]

    /// Invoked on the main actor with the latest `customTitle` read from the
    /// transcript whenever the file changes. The closure decides how to apply
    /// it (dedup, persist, refresh the row). Not called when the file has no
    /// `custom-title` line yet, nor when the title is unchanged from the last
    /// value we delivered for this terminal.
    public var onTitle: ((_ terminalID: UUID, _ title: String) -> Void)?

    /// Last title delivered per terminal — suppresses redundant callbacks
    /// (the record is re-appended every checkpoint with the same value).
    private var lastDelivered: [UUID: String] = [:]

    public init() {}

    /// Arm (or re-arm) the watch for `terminalID` against `transcriptPath`.
    /// If the file doesn't exist yet (Claude hasn't written its first line),
    /// the call is a no-op — the caller should retry once the transcript
    /// exists. In practice we arm right after the SessionStart hook captures
    /// the session id, by which point Claude has already created the file.
    public func watch(terminalID: UUID, transcriptPath: String) {
        // Same path already watched → nothing to do.
        if let existing = watches[terminalID], existing.path == transcriptPath {
            return
        }
        // A different path (or no watch yet): cancel any live watch and any
        // in-flight retry before (re)arming.
        unwatch(terminalID: terminalID)

        guard FileManager.default.fileExists(atPath: transcriptPath) else {
            // Race: the SessionStart hook fired before Claude wrote the
            // transcript. Retry on a timer instead of dropping the watch.
            scheduleArmRetry(terminalID: terminalID, transcriptPath: transcriptPath, attempt: 1)
            return
        }
        let fd = open(transcriptPath, O_EVTONLY)
        guard fd >= 0 else {
            Log.info("ClaudeTitleWatcher.watch: open() failed for \(transcriptPath), errno=\(errno)")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename, .link, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            let events = source.data
            if events.contains(.delete) || events.contains(.rename) || events.contains(.revoke) {
                // File swapped out from under us — re-arm against the new
                // inode (best-effort) and read once more.
                self.scheduleRead(terminalID: terminalID)
                self.watch(terminalID: terminalID, transcriptPath: transcriptPath)
            } else {
                self.scheduleRead(terminalID: terminalID)
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watches[terminalID] = Watch(path: transcriptPath, source: source, debounce: nil)
        // Read once on arm so a rename that happened before we started
        // watching (e.g. `claude -n` at startup, or a rename that landed
        // during a retry gap) is picked up immediately.
        scheduleRead(terminalID: terminalID)
    }

    /// Maximum arm retries and the gap between them. A freshly-spawned
    /// Claude writes its transcript within a few hundred ms of the
    /// SessionStart hook — but a **forked** session (`claude --resume
    /// <id> --fork-session`, the Team "Branch" action) copies the entire
    /// source conversation history into the new transcript file BEFORE the
    /// file first lands on disk, which for a large source can take well
    /// over a minute. The old 15s budget (30 × 500ms) expired before such
    /// forks materialised, leaving their `/rename` mirror permanently
    /// disarmed. 90 attempts × 2s ≈ 3min covers a large fork copy while
    /// still giving up eventually if the path is genuinely wrong (e.g. cwd
    /// drift). The retry is a sleeping `Task`, so a long budget is cheap.
    private static let maxArmAttempts = 90
    private static let armRetryNanos: UInt64 = 2_000_000_000

    /// Retry `watch` until the transcript file exists or we run out of
    /// attempts. Cancelled by `unwatch` (re-arm with a new path, or session
    /// teardown).
    private func scheduleArmRetry(terminalID: UUID, transcriptPath: String, attempt: Int) {
        guard attempt <= Self.maxArmAttempts else {
            Log.info("ClaudeTitleWatcher: gave up arming \(transcriptPath) after \(attempt - 1) attempts (file never appeared)")
            pendingArms[terminalID] = nil
            return
        }
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.armRetryNanos)
            guard !Task.isCancelled, let self else { return }
            // Drop our own pending marker first so `watch` (which calls
            // `unwatch`) doesn't cancel the very task we're running in.
            self.pendingArms[terminalID] = nil
            if FileManager.default.fileExists(atPath: transcriptPath) {
                self.watch(terminalID: terminalID, transcriptPath: transcriptPath)
            } else {
                self.scheduleArmRetry(terminalID: terminalID, transcriptPath: transcriptPath, attempt: attempt + 1)
            }
        }
        pendingArms[terminalID] = (path: transcriptPath, task: task)
    }

    /// Stop watching this terminal's transcript. Idempotent.
    public func unwatch(terminalID: UUID) {
        if let pending = pendingArms.removeValue(forKey: terminalID) {
            pending.task.cancel()
        }
        if var w = watches.removeValue(forKey: terminalID) {
            w.debounce?.cancel()
            w.debounce = nil
            w.source.cancel()
        }
        lastDelivered[terminalID] = nil
    }

    /// Tear everything down (app shutdown / store reset).
    public func unwatchAll() {
        for id in Set(watches.keys).union(pendingArms.keys) { unwatch(terminalID: id) }
    }

    private func scheduleRead(terminalID: UUID) {
        guard var w = watches[terminalID] else { return }
        w.debounce?.cancel()
        w.debounce = Task { @MainActor [weak self] in
            // 200ms debounce — Claude may append several lines in a burst
            // (the title plus turn records). Smaller than the state.json
            // watcher's 300ms because there's no self-write feedback loop to
            // settle here.
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let self else { return }
            self.readTranscript(terminalID: terminalID)
        }
        watches[terminalID] = w
    }

    /// Read what changed off the main thread, then apply it here. The
    /// transcript is appended on every turn record while Claude streams;
    /// the old whole-file read ran on main per write and, on a 200 MB
    /// transcript, stalled keystrokes in every other terminal.
    private func readTranscript(terminalID: UUID) {
        guard var w = watches[terminalID] else { return }
        if w.reading {
            w.dirty = true
            watches[terminalID] = w
            return
        }
        w.reading = true
        w.dirty = false
        watches[terminalID] = w
        let path = w.path, offset = w.offset, generation = w.generation
        Task.detached(priority: .utility) { [weak self] in
            let result = Self.scan(at: path, from: offset)
            await self?.applyRead(result, terminalID: terminalID, generation: generation)
        }
    }

    private func applyRead(_ result: TranscriptScan?, terminalID: UUID, generation: UUID) {
        guard var w = watches[terminalID], w.generation == generation else { return }
        w.reading = false
        if let result { w.offset = result.offset }
        let again = w.dirty
        watches[terminalID] = w
        if let title = result?.title, lastDelivered[terminalID] != title {
            lastDelivered[terminalID] = title
            onTitle?(terminalID, title)
        }
        if again { readTranscript(terminalID: terminalID) }
    }

    /// Outcome of a scan: the latest usable title in the scanned range
    /// (nil = none there) and the file size, where the next scan starts.
    struct TranscriptScan: Equatable {
        let title: String?
        let offset: UInt64
    }

    /// A `custom-title` record is one short line written in a single
    /// append, so scans search raw bytes for the marker and parse only the
    /// line around a hit — no line splitting, no carried partial lines.
    private nonisolated static let chunkSize: UInt64 = 1 << 20
    private nonisolated static let maxTitleLine = 4096
    private nonisolated static let newline = UInt8(ascii: "\n")
    private nonisolated static let marker = Data("\"custom-title\"".utf8)

    /// Scan `offset..<size` from the end in 1 MiB chunks, stopping at the
    /// newest title. `offset` 0 scans the whole file; a file that shrank
    /// below `offset` was rewritten and is rescanned whole. Nil when the
    /// file can't be read.
    nonisolated static func scan(at path: String, from offset: UInt64) -> TranscriptScan? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let floor = size < offset ? 0 : offset
        var end = size
        while end > floor {
            let start = end - min(chunkSize, end - floor)
            // Overlap one title line past `end` so a record the previous
            // chunk's seam cut in half is seen whole here.
            let readEnd = min(size, end + UInt64(maxTitleLine))
            guard (try? handle.seek(toOffset: start)) != nil,
                  let block = try? handle.read(upToCount: Int(readEnd - start)) else { return nil }
            if let title = lastTitle(in: block) {
                return TranscriptScan(title: title, offset: size)
            }
            end = start
        }
        return TranscriptScan(title: nil, offset: size)
    }

    /// The newest parseable `custom-title` record in `data`.
    private nonisolated static func lastTitle(in data: Data) -> String? {
        var searchEnd = data.endIndex
        while let hit = data.range(of: marker, options: .backwards, in: data.startIndex..<searchEnd) {
            let lineStart = data[..<hit.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? data.startIndex
            let lineEnd = data[hit.upperBound...].firstIndex(of: newline) ?? data.endIndex
            if lineEnd - lineStart <= maxTitleLine, let title = customTitle(inLine: data[lineStart..<lineEnd]) {
                return title
            }
            searchEnd = hit.lowerBound
        }
        return nil
    }

    /// The `customTitle` of a `{"type":"custom-title",…}` line, or nil for
    /// any other line (a message that merely mentions it) and a blank title.
    private nonisolated static func customTitle(inLine line: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              obj["type"] as? String == "custom-title",
              let title = obj["customTitle"] as? String,
              !title.isEmpty else {
            return nil
        }
        return title
    }

    /// The last usable `custom-title` in the whole transcript, or nil when
    /// there is none or the file can't be read.
    public nonisolated static func latestCustomTitle(inTranscriptAt path: String) -> String? {
        scan(at: path, from: 0)?.title
    }
}
