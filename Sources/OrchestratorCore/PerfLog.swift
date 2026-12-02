import Foundation
import SwiftUI

/// Lightweight, opt-in perf-timing logger. Off by default; flip via
/// the `ORC_PERF` env var or by setting `PerfLog.enabled = true` from
/// a diagnostics toggle. When disabled every public entry-point is a
/// near-zero no-op (one bool read + early return) — the wrapped work
/// in `measure(_:_:)` still runs unconditionally.
///
/// Output goes to stdout via `print` so log lines land alongside the
/// existing `[Orchestrator]` prints in a `swift run` console:
///
///     [PERF] 1.42ms PasswordsDetail.filteredEntries(scope: all, search: false) input=812 output=812
///     [PERF] render PasswordsDetail #42 (Δ 18.7ms)
///     [PERF] event tab → passwords
///
/// Logging is gated by `minDurationMs` (default 0.5ms) for `measure`
/// — sub-tick noise is dropped so the signal stays readable. Render
/// and event lines are unconditional once `enabled`.
public enum PerfLog {
    /// Master gate. Off unless `ORC_PERF` is set in the environment
    /// (any non-empty value) — assignable at runtime from a settings
    /// toggle for ad-hoc sessions.
    public static var enabled: Bool = {
        guard let value = ProcessInfo.processInfo.environment["ORC_PERF"], !value.isEmpty else {
            return false
        }
        return true
    }()

    /// Floor below which `measure` results are dropped. Tweak from a
    /// debug UI if you want sub-tick noise included.
    public static var minDurationMs: Double = 0.5

    // MARK: - measure

    /// Time `body`. Always executes the closure; only the print is
    /// gated. Logs nothing when `enabled == false`, when the elapsed
    /// time is below `minDurationMs`, or when both are true.
    public static func measure<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        guard enabled else { return try body() }
        let start = CFAbsoluteTimeGetCurrent()
        let result = try body()
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        if ms >= minDurationMs {
            print(formatMeasure(label: label, ms: ms))
        }
        return result
    }

    /// Async overload. Same gating rules.
    public static func measure<T>(_ label: String, _ body: () async throws -> T) async rethrows -> T {
        guard enabled else { return try await body() }
        let start = CFAbsoluteTimeGetCurrent()
        let result = try await body()
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        if ms >= minDurationMs {
            print(formatMeasure(label: label, ms: ms))
        }
        return result
    }

    // MARK: - render

    /// Emit a counted render line. Use at the top of a SwiftUI `body`
    /// to see how many times the view re-evaluates and how far apart
    /// the calls fire — gaps far smaller than expected (e.g. a 1ms
    /// burst of 20 renders) point at runaway state churn.
    ///
    /// The reported `Δ` is the **inter-render gap** (time since the
    /// previous render of this label), NOT the body's own duration.
    /// It includes SwiftUI diff, AppKit layout, user idle, runloop
    /// scheduling — everything between commits. To measure the body
    /// itself, wrap the body with `renderScope(_:)` instead.
    ///
    /// Per-label counters live under a lock since SwiftUI may call
    /// `body` off various queues even when state writes are
    /// main-actor-only.
    public static func render(_ label: String) {
        guard enabled else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let gapMs: Double?
        let count: Int
        renderLock.lock()
        let prior = renderCounters[label]
        let newCount = (prior?.count ?? 0) + 1
        gapMs = prior.map { (now - $0.last) * 1000.0 }
        renderCounters[label] = (newCount, now)
        count = newCount
        renderLock.unlock()
        if let gap = gapMs {
            print(String(format: "[PERF] render %@ #%d (Δ %.1fms)", label, count, gap))
        } else {
            print("[PERF] render \(label) #\(count) (first)")
        }
    }

    /// Open a body-duration scope. Call at the top of a SwiftUI `body`
    /// computed property; the returned `PerfRenderScope` value lives
    /// for the lifetime of the body expression, and its `deinit` logs
    /// the elapsed wall-clock alongside the same per-label counter the
    /// gap-tracking `render(_:)` uses. Typical use:
    ///
    ///     var body: some View {
    ///         let _ = PerfLog.renderScope("PasswordsDetail")
    ///         return VStack { ... }
    ///     }
    ///
    /// The scope handle is a reference type so its lifetime is tied to
    /// the enclosing expression's autorelease pool rather than the
    /// stack frame of the property accessor (`defer` doesn't fire from
    /// inside a `body` that returns a view literal). On `deinit` the
    /// scope emits:
    ///
    ///     [PERF] render PasswordsDetail #59 body=3.2ms gap=697.0ms
    ///
    /// where `body=` is the body's own evaluation time and `gap=` is
    /// the time since the previous render of the same label.
    ///
    /// When `enabled == false` the call returns a sentinel that does
    /// nothing on `deinit`, so the cost in normal builds is one object
    /// alloc + zero log work.
    @discardableResult
    public static func renderScope(_ label: String) -> PerfRenderScope {
        guard enabled else { return PerfRenderScope.disabled }
        return PerfRenderScope(label: label, start: CFAbsoluteTimeGetCurrent())
    }

    // MARK: - event

    /// One-off marker with no timing. Use for state transitions like
    /// "tab → passwords" or "search draft '<prefix>'" so the log shows
    /// the user action that triggered the following burst of renders.
    public static func event(_ label: String) {
        guard enabled else { return }
        print("[PERF] event \(label)")
    }

    // MARK: - commit phase

    /// Mark the start of the AppKit commit phase from inside a SwiftUI
    /// `body`. Pair with `commitMark(_:)` fired from a marker view's
    /// `.onAppear` inside the rendered subtree. The elapsed delta is the
    /// wall-clock between "SwiftUI body returned for this label" and
    /// "AppKit actually attached the marker view" — i.e. SwiftUI diff,
    /// AppKit layout, NSView creation/destruction, animation tick.
    ///
    /// This is the gap that `renderScope(_:)` cannot see: `body=` only
    /// covers the closure's own execution. With LazyVStack growing from
    /// 4 → 823 rows, `body=` reads ~0ms while the user waits 1–2s for
    /// AppKit to allocate hundreds of NSStackViews. `commitBegin` /
    /// `commitMark` make that wait visible.
    ///
    /// Each label keeps the most recent begin timestamp only — there is
    /// no queue. A subsequent `commitBegin` before the previous mark
    /// arrives overwrites the start time, which is the desired behavior
    /// for our use (every body call defines a new commit window).
    public static func commitBegin(_ label: String) {
        guard enabled else { return }
        let now = CFAbsoluteTimeGetCurrent()
        commitLock.lock()
        commitStarts[label] = now
        commitLock.unlock()
    }

    /// Mark the end of an AppKit commit phase. Logs elapsed time since
    /// the matching `commitBegin(_:)`. Typically called from a marker
    /// view's `.onAppear` embedded inside the list/stack whose commit
    /// you're measuring.
    public static func commitMark(_ label: String) {
        guard enabled else { return }
        let now = CFAbsoluteTimeGetCurrent()
        commitLock.lock()
        let start = commitStarts.removeValue(forKey: label)
        commitLock.unlock()
        if let start = start {
            let ms = (now - start) * 1000.0
            print(String(format: "[PERF] commit %@ %.1fms", label, ms))
        } else {
            print("[PERF] commit \(label) (no matching begin)")
        }
    }

    // MARK: - counters (for high-frequency call summaries)

    /// Bump a named counter. Use in cache hot paths where logging
    /// every individual call would drown the signal — call `flush`
    /// from a periodic timer or a render boundary to emit the totals.
    public static func bump(_ label: String, by amount: Int = 1) {
        guard enabled else { return }
        counterLock.lock()
        counters[label, default: 0] += amount
        counterLock.unlock()
    }

    /// Print + reset all named counters. Call after the action you
    /// were measuring so the totals are scoped to that action rather
    /// than the lifetime of the app.
    public static func flushCounters(_ prefix: String = "counters") {
        guard enabled else { return }
        counterLock.lock()
        let snapshot = counters
        counters.removeAll(keepingCapacity: true)
        counterLock.unlock()
        guard !snapshot.isEmpty else { return }
        let pairs = snapshot
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
        print("[PERF] \(prefix) \(pairs)")
    }

    // MARK: - internals

    private static let renderLock = NSLock()
    nonisolated(unsafe) private static var renderCounters: [String: (count: Int, last: Double)] = [:]

    private static let counterLock = NSLock()
    nonisolated(unsafe) private static var counters: [String: Int] = [:]

    private static let commitLock = NSLock()
    nonisolated(unsafe) private static var commitStarts: [String: Double] = [:]

    private static func formatMeasure(label: String, ms: Double) -> String {
        String(format: "[PERF] %.2fms %@", ms, label)
    }

    // MARK: - render-scope plumbing (called from PerfRenderScope.deinit)

    fileprivate static func finishRenderScope(label: String, bodyMs: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        let gapMs: Double?
        let count: Int
        renderLock.lock()
        let prior = renderCounters[label]
        let newCount = (prior?.count ?? 0) + 1
        gapMs = prior.map { (now - $0.last) * 1000.0 }
        renderCounters[label] = (newCount, now)
        count = newCount
        renderLock.unlock()
        if let gap = gapMs {
            print(String(format: "[PERF] render %@ #%d body=%.1fms gap=%.1fms", label, count, bodyMs, gap))
        } else {
            print(String(format: "[PERF] render %@ #%d body=%.1fms (first)", label, count, bodyMs))
        }
    }
}

/// Invisible marker view that calls `PerfLog.commitMark(label)` on
/// `.onAppear`. Embed inside a list/stack subtree alongside a matching
/// `PerfLog.commitBegin(label)` at the top of the enclosing `body` to
/// measure the AppKit commit phase — the wall-clock between body return
/// and the marker view actually being attached.
///
/// Usage:
///
///     var body: some View {
///         PerfLog.commitBegin("PasswordsDetail.entryList")
///         return ScrollView {
///             LazyVStack {
///                 PerfCommitMarker("PasswordsDetail.entryList.firstRow")
///                 ForEach(entries) { ... }
///             }
///         }
///     }
///
/// The marker takes zero layout space (`.frame(width: 0, height: 0)`)
/// and does no rendering work beyond firing the `.onAppear`. When
/// `PerfLog.enabled` is false, the `.onAppear` body is a one-bool no-op.
public struct PerfCommitMarker: View {
    private let label: String

    public init(_ label: String) { self.label = label }

    public var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { PerfLog.commitMark(label) }
    }
}

/// RAII handle returned by `PerfLog.renderScope(_:)`. The body's
/// elapsed time is logged in `deinit`, so the handle's lifetime
/// matches the enclosing `body` expression. Reference type because a
/// struct's `deinit` doesn't exist and `defer` can't reach through a
/// view-returning expression. See `PerfLog.renderScope(_:)`.
public final class PerfRenderScope {
    private let label: String
    private let start: Double
    private let active: Bool

    fileprivate init(label: String, start: Double) {
        self.label = label
        self.start = start
        self.active = true
    }

    private init() {
        self.label = ""
        self.start = 0
        self.active = false
    }

    /// Cheap sentinel used when `PerfLog.enabled == false`. Skips the
    /// timing read and the print on `deinit`.
    fileprivate static let disabled = PerfRenderScope()

    deinit {
        guard active else { return }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        PerfLog.finishRenderScope(label: label, bodyMs: ms)
    }
}
