import AppKit
import Darwin
import OrchestratorShared

/// Always-on recorder for terminal input lag. Writes to
/// `logs/input-lag.log` (beside `orchestrator.log`) and nowhere else.
///
/// It measures three things, which together say *where* a slow keystroke
/// spent its time:
///
/// - **queue**: how long a keyDown sat in the event queue before AppKit
///   dispatched it (`systemUptime - event.timestamp`). High = the main
///   thread was busy when you typed.
/// - **stall**: a watchdog on a utility queue pings the main queue every
///   50ms and records how late the ping runs. Catches every main-thread
///   block, typed into or not. A stall still running past
///   `sampleAfterMs` triggers one `/usr/bin/sample` of this process into
///   `logs/stall-<time>.txt` (rate-limited), so the log names the culprit.
/// - **echo**: keystroke → the focused terminal's next PTY output burst.
///   High echo with low queue/stall = the child (Claude's node TUI) is
///   slow, not the app.
///
/// Individual events above the warn thresholds are logged as they happen;
/// a summary (p50/p95/max, PTY throughput, app CPU, load average, plus the
/// app's `contextProvider` string) is logged every 60s when anything
/// happened. Cost when idle: 20 main-queue no-op blocks per second.
///
/// It is also the sink for `PerfTrace` spans and interactions (a `spans`
/// line per minute), the main run loop's busy share (`mainBusy=` on the
/// summary), main-thread PTY parse time (`ptyMain=`), and turns each
/// stall sample into a `stall-top` line (`StallSampleDigest`).
public final class InputLagMonitor: @unchecked Sendable {
    public static let shared = InputLagMonitor()

    /// Warn thresholds (ms) for per-event lines.
    public var queueWarnMs: Double = 50
    public var echoWarnMs: Double = 200
    public var stallWarnMs: Double = 100
    /// An ongoing stall this long captures a `sample` of the process.
    public var sampleAfterMs: Double = 400

    /// Extra context for the summary line (tab, working agents, …). Called
    /// on the main actor once a minute.
    @MainActor public var contextProvider: (() -> String)?

    private let queue = DispatchQueue(label: "orc.input-lag", qos: .utility)
    private let writeQueue = DispatchQueue(label: "orc.input-lag.write", qos: .background)
    private var watchdog: DispatchSourceTimer?
    private var summaryTimer: DispatchSourceTimer?
    private var keyMonitor: Any?

    private let lock = NSLock()
    private var queueDelays: [Double] = []
    private var echoes: [Double] = []
    private var stalls: [Double] = []
    private var ptyBursts = 0
    private var ptyBytes = 0
    private var ptyMainMs: Double = 0
    private var spans: [String: [Double]] = [:]
    /// The last interaction / slow span and when, for `stall … during=`.
    private var activity: (label: String, at: TimeInterval)?

    /// Watchdog state — touched only on `queue`.
    private var pingSentAt: TimeInterval?
    private var pingSampled = false
    private var lastSampleAt: TimeInterval = 0
    private var lastCPU: (wall: TimeInterval, cpu: TimeInterval)?

    private static let sampleCooldown: TimeInterval = 120
    /// A stall this soon after an interaction is attributed to it.
    private static let activityWindow: TimeInterval = 3
    private static let echoTimeout: TimeInterval = 3
    private static let maxLogBytes = 5 * 1024 * 1024

    private init() {}

    // MARK: - Lifecycle

    @MainActor
    public func start() {
        guard watchdog == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.keyEvent(event)
            return event
        }
        let dog = DispatchSource.makeTimerSource(queue: queue)
        dog.schedule(deadline: .now() + 1, repeating: .milliseconds(50), leeway: .milliseconds(5))
        dog.setEventHandler { [weak self] in self?.watchdogTick() }
        dog.resume()
        watchdog = dog
        let summary = DispatchSource.makeTimerSource(queue: queue)
        summary.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(1))
        summary.setEventHandler { [weak self] in self?.emitSummary() }
        summary.resume()
        summaryTimer = summary
        MainRunLoopTracker.shared.install()
        write("start pid=\(getpid()) thresholds queue=\(Int(queueWarnMs))ms echo=\(Int(echoWarnMs))ms stall=\(Int(stallWarnMs))ms")
    }

    // MARK: - Keystrokes

    @MainActor
    private func keyEvent(_ event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        let delayMs = max(0, (now - event.timestamp) * 1000)
        lock.lock(); queueDelays.append(delayMs); lock.unlock()
        let terminal = event.window?.firstResponder as? TerminalHostView
        terminal?.keystrokeAt = now
        terminal?.lastUserKeystrokeAt = now
        if delayMs >= queueWarnMs {
            write(String(format: "key-queue %.0fms", delayMs) + (terminal.map { " terminal=\($0.lagLabel)" } ?? ""))
        }
    }

    /// Called by `TerminalHostView.dataReceived` for every PTY burst.
    /// `keystrokeAt` is the uptime of the last unanswered keystroke into
    /// that terminal; returns nil so the caller clears it.
    func ptyBurst(bytes: Int, keystrokeAt: TimeInterval?, label: @autoclosure () -> String) {
        lock.lock()
        ptyBursts += 1
        ptyBytes += bytes
        lock.unlock()
        guard let keystrokeAt else { return }
        let echo = ProcessInfo.processInfo.systemUptime - keystrokeAt
        guard echo < Self.echoTimeout else { return }
        let ms = echo * 1000
        lock.lock(); echoes.append(ms); lock.unlock()
        if ms >= echoWarnMs {
            write(String(format: "echo %.0fms terminal=%@", ms, label()))
        }
    }

    /// Main-thread time `super.dataReceived` (the terminal parser) took for one burst.
    func ptyProcessed(ms: Double, label: @autoclosure () -> String) {
        lock.lock(); ptyMainMs += ms; lock.unlock()
        if ms >= stallWarnMs {
            write(String(format: "pty-parse %.0fms terminal=%@", ms, label()))
        }
    }

    // MARK: - Spans (PerfTrace)

    func recordSpan(_ name: String, ms: Double, warnMs: Double, detail: String) {
        lock.lock()
        spans[name, default: []].append(ms)
        if ms >= warnMs { activity = (name, ProcessInfo.processInfo.systemUptime) }
        lock.unlock()
        guard ms >= warnMs else { return }
        write(String(format: "span %@ %.0fms", name, ms) + (detail.isEmpty ? "" : " \(detail)"))
    }

    func recordInteraction(_ name: String, detail: String, firstMs: Double, settleMs: Double?) {
        let key = "ui.\(name)"
        lock.lock(); spans[key, default: []].append(firstMs); lock.unlock()
        let settle = settleMs.map { String(format: "%.0fms", $0) } ?? "unsettled"
        guard firstMs >= 100 || (settleMs ?? .infinity) >= 300 else { return }
        write(String(format: "ui %@ %@ first=%.0fms settle=%@", name, detail, firstMs, settle))
    }

    /// Something the user did (or a slow span) that later stalls belong to.
    func noteActivity(_ label: String) {
        lock.lock(); activity = (label, ProcessInfo.processInfo.systemUptime); lock.unlock()
    }

    private func activityLabel(around time: TimeInterval) -> String {
        lock.lock(); defer { lock.unlock() }
        guard let activity, time - activity.at <= Self.activityWindow, time >= activity.at - 0.05 else { return "" }
        return " during=\(activity.label)"
    }

    // MARK: - Main-thread watchdog

    private func watchdogTick() {
        let now = ProcessInfo.processInfo.systemUptime
        if let sent = pingSentAt {
            // Previous ping still waiting on main → a stall in progress.
            let ongoingMs = (now - sent) * 1000
            if ongoingMs >= sampleAfterMs, !pingSampled, now - lastSampleAt >= Self.sampleCooldown {
                pingSampled = true
                lastSampleAt = now
                captureSample(ongoingMs: ongoingMs)
            }
            return
        }
        pingSentAt = now
        DispatchQueue.main.async { [weak self] in
            let ran = ProcessInfo.processInfo.systemUptime
            // Occluded / backgrounded apps get their timers coalesced;
            // only an active app's lateness is lag a user can feel.
            let active = NSApp?.isActive ?? true
            self?.queue.async { self?.pingReturned(sent: now, ran: ran, active: active) }
        }
    }

    private func pingReturned(sent: TimeInterval, ran: TimeInterval, active: Bool) {
        pingSentAt = nil
        pingSampled = false
        let ms = (ran - sent) * 1000
        guard active, ms >= stallWarnMs else { return }
        lock.lock(); stalls.append(ms); lock.unlock()
        write(String(format: "stall %.0fms (main thread blocked)", ms) + activityLabel(around: sent))
    }

    /// One `sample` of this process while the stall is still running.
    /// Runs entirely off main; output lands next to the log.
    private func captureSample(ongoingMs: Double) {
        let stamp = Self.fileStamp.string(from: Date())
        let path = (LogPath.dir() as NSString).appendingPathComponent("stall-\(stamp).txt")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        proc.arguments = [String(getpid()), "2", "5", "-mayDie", "-file", path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] p in
            self?.write("stall sample done status=\(p.terminationStatus) file=\(path)")
            guard p.terminationStatus == 0,
                  let text = try? String(contentsOfFile: path, encoding: .utf8),
                  let digest = StallSampleDigest.parse(text) else { return }
            self?.write(digest.line)
        }
        do {
            try proc.run()
            write(String(format: "stall ongoing %.0fms — sampling main thread to %@", ongoingMs, path))
        } catch {
            write("stall sample failed: \(error)")
        }
    }

    // MARK: - Summary

    private func emitSummary() {
        lock.lock()
        let q = queueDelays, e = echoes, s = stalls, bursts = ptyBursts, bytes = ptyBytes, ptyMs = ptyMainMs
        let spanSnapshot = spans
        queueDelays.removeAll(keepingCapacity: true)
        echoes.removeAll(keepingCapacity: true)
        stalls.removeAll(keepingCapacity: true)
        spans.removeAll(keepingCapacity: true)
        ptyBursts = 0
        ptyBytes = 0
        ptyMainMs = 0
        lock.unlock()

        let cpu = appCPUPercent()
        let rss = Self.footprintMB()
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)
        let spanLine = Self.spansLine(spanSnapshot)
        DispatchQueue.main.async { [weak self] in
            let (context, busy) = MainActor.assumeIsolated {
                (self?.contextProvider?() ?? "", MainRunLoopTracker.shared.takeBusy())
            }
            // Busy main with no keys or stalls is still worth a line.
            guard !q.isEmpty || !s.isEmpty || busy.percent >= 20 || spanLine != nil else { return }
            let keys: String = "summary 60s keys=\(q.count) queue[\(Self.stats(q))] echo[\(Self.stats(e))] "
            let stallPart: String = "stalls=\(s.count) maxStall=\(Int(s.max() ?? 0))ms "
            let mainPart = String(format: "mainBusy=%.0f%% passes=%d longestPass=%.0fms ", busy.percent, busy.passes, busy.longestMs)
            let ptyPart = String(format: "pty bursts=%d %.1fMB ptyMain=%.0fms appCPU=%.0f%% rss=%dMB load=%.1f",
                                 bursts, Double(bytes) / 1_048_576, ptyMs, cpu, rss, load[0])
            let line = keys + stallPart + mainPart + ptyPart
            self?.write(context.isEmpty ? line : "\(line) | \(context)")
            if let spanLine { self?.write(spanLine) }
        }
    }

    /// App CPU% (all threads, 100 = one core) since the previous summary.
    private func appCPUPercent() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        let wall = ProcessInfo.processInfo.systemUptime
        defer { lastCPU = (wall, cpu) }
        guard let last = lastCPU, wall > last.wall else { return 0 }
        return (cpu - last.cpu) / (wall - last.wall) * 100
    }

    /// `spans 60s ui.tab n=3 p50=40 max=812ms ; …`, slowest names first.
    static func spansLine(_ spans: [String: [Double]], limit: Int = 12) -> String? {
        guard !spans.isEmpty else { return nil }
        struct Entry { let name: String; let values: [Double]; let max: Double }
        let entries: [Entry] = spans.map { Entry(name: $0.key, values: $0.value, max: $0.value.max() ?? 0) }
        let slowest = entries.sorted { a, b in a.max != b.max ? a.max > b.max : a.name < b.name }.prefix(limit)
        let parts: [String] = slowest.map { e in "\(e.name) n=\(e.values.count) \(stats(e.values))" }
        return "spans 60s " + parts.joined(separator: " ; ")
    }

    /// Physical footprint (what Activity Monitor shows), in MB.
    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }

    static func stats(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "-" }
        let sorted = values.sorted()
        func pct(_ p: Double) -> Int { Int(sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]) }
        return "p50=\(pct(0.5)) p95=\(pct(0.95)) max=\(Int(sorted.last!))ms"
    }

    // MARK: - Output

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let fileStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private func write(_ message: String) {
        let date = Date()
        writeQueue.async {
            let line = "\(Self.isoFormatter.string(from: date)) \(message)\n"
            let path = (LogPath.dir() as NSString).appendingPathComponent("input-lag.log")
            if let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int,
               size > Self.maxLogBytes {
                let rolled = path + ".1"
                try? FileManager.default.removeItem(atPath: rolled)
                try? FileManager.default.moveItem(atPath: path, toPath: rolled)
            }
            guard let fp = fopen(path, "a") else { return }
            fputs(line, fp)
            fclose(fp)
        }
    }
}
