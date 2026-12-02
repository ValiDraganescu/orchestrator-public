import Foundation

/// Drives running captures while the app runs: one loop per capture that
/// wakes at least once a minute, takes the hourly reading when its slot
/// came (a slot missed while the Mac slept is counted, and the next
/// reading covers it), takes the final reading at `endsAt` and analyzes.
/// Sampling captures also poll `pg_stat_activity` once a second.
///
/// Holds the in-memory state the store's extensions can't (one runner per
/// store). Everything durable is in the repository: a relaunch rebuilds
/// it (`DatabaseExplorerStore.resumeCaptures`).
@MainActor
final class CaptureRunner {
    /// Test seams: the clock, the slot length, the longest sleep.
    static var now: () -> Date = { Date() }
    static var hour: TimeInterval = 3_600
    static var tick: TimeInterval = 60
    static var samplingInterval: TimeInterval = 1
    /// After a failed reading, wait this long before trying again.
    static var retryDelay: TimeInterval = 300
    static var minimumWindow: TimeInterval = 60

    private static var runners: [ObjectIdentifier: CaptureRunner] = [:]

    static func shared(for store: DatabaseExplorerStore) -> CaptureRunner {
        let key = ObjectIdentifier(store)
        if let r = runners[key], r.store === store { return r }
        let r = CaptureRunner(store: store)
        runners[key] = r
        return r
    }

    private weak var store: DatabaseExplorerStore?
    private var loops: [UUID: Task<Void, Never>] = [:]
    private var samplerLoops: [UUID: Task<Void, Never>] = [:]
    var samplers: [UUID: ActivitySampler] = [:]
    var lastReadingAt: [UUID: Date] = [:]
    var retryAt: [UUID: Date] = [:]
    var storedTexts: [UUID: Set<StatementKey>] = [:]
    /// Captures being finished (no more hourly readings).
    var finishing: Set<UUID> = []
    /// Postgres reads per connection run one after another, so a capture
    /// reading never interleaves with a sample or an EXPLAIN on the shared
    /// background session.
    private var gates: [UUID: Task<Void, Never>] = [:]

    private init(store: DatabaseExplorerStore) {
        self.store = store
    }

    func serialized<T>(_ connectionID: UUID, _ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = gates[connectionID]
        let task = Task { @MainActor () async throws -> T in
            _ = await previous?.value
            return try await operation()
        }
        gates[connectionID] = Task { _ = try? await task.value }
        return try await task.value
    }

    func start(_ capture: Capture) {
        guard loops[capture.id] == nil else { return }
        let id = capture.id
        loops[id] = Task { [weak self] in
            await self?.loop(id)
            self?.loops[id] = nil
        }
        if capture.mode == .sampling, !capture.isScheduled { startSampling(capture) }
    }

    func startSampling(_ capture: Capture) {
        guard samplerLoops[capture.id] == nil else { return }
        if samplers[capture.id] == nil { samplers[capture.id] = ActivitySampler() }
        let id = capture.id
        samplerLoops[id] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let store = self.store else { return }
                await store.sampleActivity(captureID: id)
                try? await Task.sleep(nanoseconds: UInt64(Self.samplingInterval * 1_000_000_000))
            }
        }
    }

    /// Stops the loops (not the capture: the store finishes it).
    func stop(_ id: UUID, keepLoop: Bool = false) {
        if !keepLoop { loops.removeValue(forKey: id)?.cancel() }
        samplerLoops.removeValue(forKey: id)?.cancel()
    }

    func forget(_ id: UUID) {
        stop(id)
        samplers[id] = nil
        lastReadingAt[id] = nil
        retryAt[id] = nil
        storedTexts[id] = nil
        finishing.remove(id)
    }

    private func loop(_ id: UUID) async {
        while !Task.isCancelled {
            guard let store, let capture = store.storedCapture(id), capture.status == .running, !finishing.contains(id) else { return }
            let now = Self.now()
            if capture.isScheduled {
                if now < capture.startedAt {
                    await sleep(capture.startedAt.timeIntervalSince(now))
                } else {
                    await store.beginScheduledCapture(id)
                }
                continue
            }
            if now >= capture.endsAt {
                // Detach from this loop first: finishing cancels loops.
                loops[id] = nil
                await store.completeCapture(id, analyze: true, stoppedEarly: false)
                return
            }
            let last = lastReadingAt[id] ?? capture.startedAt
            var next = CaptureSchedule.nextReading(start: capture.startedAt, end: capture.endsAt, last: last, hour: Self.hour)
            if let retry = retryAt[id], retry > next { next = min(retry, capture.endsAt) }
            if now >= next, next < capture.endsAt {
                await store.takeHourlyReading(id)
                continue
            }
            await sleep(next.timeIntervalSince(now))
        }
    }

    private func sleep(_ seconds: TimeInterval) async {
        let s = min(max(seconds, 0.01), Self.tick)
        try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
    }
}
