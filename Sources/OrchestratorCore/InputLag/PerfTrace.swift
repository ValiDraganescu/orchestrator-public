import AppKit
import os

/// Always-on timing of named spans, written to `logs/input-lag.log` by
/// `InputLagMonitor` and mirrored as os_signpost intervals (subsystem
/// `com.orchestrator.Orchestrator`, category `PerfTrace`) for Instruments.
///
/// - `measure`: a synchronous block (state save, tree load, …).
/// - `record`: a duration measured elsewhere (a control command).
/// - `interaction`: a user action (tab, project, terminal switch) timed
///   until the main thread first goes back to the run loop (`first`, the
///   frame the action produced) and until it goes idle (`settle`, the
///   follow-up work: tasks, onChange chains, late layouts).
///
/// A span past its warn threshold gets its own line; every span lands in
/// the per-minute `spans` line (count, p50, max per name).
public enum PerfTrace {
    static let signposter = OSSignposter(subsystem: "com.orchestrator.Orchestrator", category: "PerfTrace")

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Time `body` (any thread). `detail` is only built for a slow span.
    @discardableResult
    public static func measure<T>(
        _ name: String,
        warnMs: Double = 50,
        detail: @autoclosure () -> String = "",
        _ body: () throws -> T
    ) rethrows -> T {
        let state = signposter.beginInterval("span", id: signposter.makeSignpostID(), "\(name, privacy: .public)")
        let start = now
        defer {
            let ms = (now - start) * 1000
            signposter.endInterval("span", state)
            InputLagMonitor.shared.recordSpan(name, ms: ms, warnMs: warnMs, detail: ms >= warnMs ? detail() : "")
        }
        return try body()
    }

    /// A duration measured by the caller.
    public static func record(_ name: String, ms: Double, warnMs: Double = 50, detail: @autoclosure () -> String = "") {
        InputLagMonitor.shared.recordSpan(name, ms: ms, warnMs: warnMs, detail: ms >= warnMs ? detail() : "")
    }

    /// A user action starting now; finished by the main run loop observer.
    @MainActor
    public static func interaction(_ name: String, _ detail: String = "") {
        MainRunLoopTracker.shared.begin(name: name, detail: detail)
    }
}

/// One observer on the main run loop (common modes, ordered last so it
/// runs after SwiftUI's graph flush and the Core Animation commit).
/// Accounts main-thread busy time (wake → sleep) for the minute summary
/// and finishes pending interactions.
@MainActor
final class MainRunLoopTracker {
    static let shared = MainRunLoopTracker()

    /// The main thread asleep this long after an interaction's work = settled.
    private static let settleGap: TimeInterval = 0.04
    /// Give up on an interaction that never settles (constant PTY traffic).
    private static let settleCap: TimeInterval = 5

    private struct Pending {
        let name: String
        let detail: String
        let start: TimeInterval
        var first: TimeInterval?
        let signpost: OSSignpostIntervalState
    }

    private var observer: CFRunLoopObserver?
    private var wokeAt: TimeInterval?
    private var sleptAt: TimeInterval?
    private var pending: [Pending] = []
    private var wakeScheduled = false

    /// Busy time and pass count since the last `takeBusy()`.
    private var busy: TimeInterval = 0
    private var passes = 0
    private var longestPass: TimeInterval = 0
    private var windowStart = PerfTrace.now

    func install() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let obs = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { _, activity in
            MainActor.assumeIsolated {
                MainRunLoopTracker.shared.handle(activity)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
        observer = obs
        wokeAt = PerfTrace.now
    }

    func begin(name: String, detail: String) {
        let state = PerfTrace.signposter.beginInterval("interaction", id: PerfTrace.signposter.makeSignpostID(), "\(name, privacy: .public) \(detail, privacy: .public)")
        pending.append(Pending(name: name, detail: detail, start: PerfTrace.now, signpost: state))
        InputLagMonitor.shared.noteActivity("ui.\(name) \(detail)")
    }

    /// Busy fraction of the main thread since the previous call.
    func takeBusy() -> (percent: Double, passes: Int, longestMs: Double) {
        let now = PerfTrace.now
        let window = max(0.001, now - windowStart)
        defer { busy = 0; passes = 0; longestPass = 0; windowStart = now }
        return (busy / window * 100, passes, longestPass * 1000)
    }

    private func handle(_ activity: CFRunLoopActivity) {
        let now = PerfTrace.now
        if activity == .afterWaiting {
            if let slept = sleptAt, !pending.isEmpty {
                if now - slept >= Self.settleGap { finishAll(settledAt: slept) }
            }
            wokeAt = now
            sleptAt = nil
        } else if activity == .beforeWaiting {
            if let woke = wokeAt {
                let pass = now - woke
                busy += pass
                passes += 1
                longestPass = max(longestPass, pass)
            }
            wokeAt = nil
            sleptAt = now
            guard !pending.isEmpty else { return }
            for i in pending.indices where pending[i].first == nil {
                pending[i].first = now
            }
            pending.removeAll { p in
                guard now - p.start > Self.settleCap else { return false }
                finish(p, settledAt: nil)
                return true
            }
            scheduleWake()
        }
    }

    /// Wake the run loop after the settle gap so an idle app still
    /// finishes its pending interactions (the wake itself is the check).
    private func scheduleWake() {
        guard !wakeScheduled else { return }
        wakeScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleGap + 0.01) { [weak self] in
            self?.wakeScheduled = false
        }
    }

    private func finishAll(settledAt: TimeInterval) {
        let done = pending.filter { $0.first != nil }
        pending.removeAll { $0.first != nil }
        for p in done { finish(p, settledAt: settledAt) }
    }

    private func finish(_ p: Pending, settledAt: TimeInterval?) {
        PerfTrace.signposter.endInterval("interaction", p.signpost)
        let firstMs = ((p.first ?? PerfTrace.now) - p.start) * 1000
        let settleMs = settledAt.map { ($0 - p.start) * 1000 }
        InputLagMonitor.shared.recordInteraction(p.name, detail: p.detail, firstMs: firstMs, settleMs: settleMs)
    }
}
