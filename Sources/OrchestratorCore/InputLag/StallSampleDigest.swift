import Foundation

/// Reads a `/usr/bin/sample` report and names what the main thread was
/// doing, so a stall sample becomes one `stall-top` line in the log
/// instead of a 500KB file someone has to read.
///
/// - `appFrames`: our own frames (`(in Orchestrator)`) by inclusive
///   sample count, thunks and `main` dropped, recursion counted once.
/// - `leaves`: the heaviest self-time frames from any image, for stalls
///   that sit inside SwiftUI / AppKit / Core Animation.
/// - `idle`: samples where main was asleep in the run loop: a high share
///   means `sample` started after the stall had already ended.
struct StallSampleDigest: Equatable {
    var mainSamples = 0
    var idle = 0
    var appFrames: [(name: String, count: Int)] = []
    var leaves: [(name: String, count: Int)] = []

    static func == (a: Self, b: Self) -> Bool {
        a.mainSamples == b.mainSamples && a.idle == b.idle
            && a.appFrames.map(\.name) == b.appFrames.map(\.name) && a.appFrames.map(\.count) == b.appFrames.map(\.count)
            && a.leaves.map(\.name) == b.leaves.map(\.name) && a.leaves.map(\.count) == b.leaves.map(\.count)
    }

    /// The log line body.
    var line: String {
        let pct = mainSamples > 0 ? idle * 100 / mainSamples : 0
        var out = "stall-top main=\(mainSamples) idle=\(idle) (\(pct)%)"
        if !appFrames.isEmpty {
            out += " | app: " + appFrames.map { "\($0.count) \($0.name)" }.joined(separator: " ; ")
        }
        if !leaves.isEmpty {
            out += " | leaf: " + leaves.map { "\($0.count) \($0.name)" }.joined(separator: " ; ")
        }
        return out
    }

    private struct Row {
        let depth: Int
        let count: Int
        let frame: String
    }

    static func parse(_ text: String, topApp: Int = 5, topLeaves: Int = 3) -> StallSampleDigest? {
        var rows: [Row] = []
        var digest = StallSampleDigest()
        var inMain = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if !inMain {
                // `sample` names it either way, depending on what main was running.
                guard line.contains("com.apple.main-thread") || line.contains(": Main Thread") else { continue }
                inMain = true
                digest.mainSamples = Int(line.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }) ?? 0
                continue
            }
            guard line.hasPrefix("    +") else { break }
            guard let row = parseRow(line) else { continue }
            rows.append(row)
        }
        guard inMain else { return nil }

        var inclusive: [String: Int] = [:]
        var selfTime: [String: Int] = [:]
        var childSum = [Int](repeating: 0, count: rows.count)
        var waiting = [Bool](repeating: false, count: rows.count)
        var stack: [Int] = []
        for (i, row) in rows.enumerated() {
            while let last = stack.last, rows[last].depth >= row.depth { stack.removeLast() }
            if let parent = stack.last {
                childSum[parent] += row.count
                waiting[i] = waiting[parent]
            }
            if row.frame.hasPrefix("__CFRunLoopServiceMachPort") { waiting[i] = true }
            if isAppFrame(row.frame), !stack.contains(where: { rows[$0].frame == row.frame }) {
                inclusive[row.frame, default: 0] += row.count
            }
            stack.append(i)
        }
        for (i, row) in rows.enumerated() {
            let own = row.count - childSum[i]
            guard own > 0 else { continue }
            if waiting[i], row.frame.hasPrefix("mach_msg") {
                digest.idle += own
            } else {
                selfTime[row.frame, default: 0] += own
            }
        }
        digest.appFrames = top(inclusive, topApp).map { (shortName($0.name), $0.count) }
        digest.leaves = top(selfTime, topLeaves).map { (shortName($0.name), $0.count) }
        return digest
    }

    private static func top(_ counts: [String: Int], _ n: Int) -> [(name: String, count: Int)] {
        counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(n)
            .map { ($0.key, $0.value) }
    }

    /// `    + ! :  123 frame (in Image) + 60  [0x…]  file:line` → depth = column of the count.
    private static func parseRow(_ line: String) -> Row? {
        let chars = Array(line)
        var i = 0
        while i < chars.count, " +!:|".contains(chars[i]) { i += 1 }
        let digitsStart = i
        while i < chars.count, chars[i].isNumber { i += 1 }
        guard i > digitsStart, i < chars.count, chars[i] == " ",
              let count = Int(String(chars[digitsStart..<i])) else { return nil }
        var frame = String(chars[(i + 1)...])
        if let r = frame.range(of: "  [0x") { frame = String(frame[..<r.lowerBound]) }
        if let r = frame.range(of: #"\) \+ [0-9,]+$"#, options: .regularExpression) {
            frame = String(frame[..<frame.index(after: r.lowerBound)])
        }
        return Row(depth: digitsStart, count: count, frame: frame.trimmingCharacters(in: .whitespaces))
    }

    private static func isAppFrame(_ frame: String) -> Bool {
        guard frame.hasSuffix("(in Orchestrator)") else { return false }
        let skip = ["Orchestrator_main", "thunk for", "partial apply", "specialized thunk", "DYLD-STUB", "MainActor.assumeIsolated", "main "]
        return !skip.contains { frame.hasPrefix($0) || frame.contains("static MainActor.assumeIsolated") }
    }

    private static func shortName(_ frame: String) -> String {
        var name = frame
        if let r = name.range(of: "  (in ") { name = String(name[..<r.lowerBound]) }
        return String(name.prefix(140))
    }
}
