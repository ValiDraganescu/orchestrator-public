import Foundation

/// How findings print numbers, sizes and ages (`3,410`, `458k`, `61 MB`,
/// `1,184 ms`, `9 days`). Fixed English formatting, independent of the
/// Mac's locale, so copied findings read the same everywhere.
enum FindingText {
    /// `3410` → `3,410`.
    static func count(_ n: Int64) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return n < 0 ? "-" + out : out
    }

    static func count(_ n: Int) -> String { count(Int64(n)) }

    /// `458_000` → `458k`, `1_210_000` → `1.2M`, under 10k as a plain count.
    static func compact(_ n: Int64) -> String {
        let v = Double(n)
        if abs(v) >= 1_000_000_000 { return trimmed(v / 1_000_000_000) + "B" }
        if abs(v) >= 1_000_000 { return trimmed(v / 1_000_000) + "M" }
        if abs(v) >= 10_000 { return trimmed(v / 1_000) + "k" }
        return count(n)
    }

    /// One decimal under 100 (`1.2`, `41.8`), none above (`458`), no `.0`.
    private static func trimmed(_ v: Double) -> String {
        if abs(v) >= 100 { return String(Int(v.rounded())) }
        let s = String(format: "%.1f", v)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }

    /// `1184.2` → `1,184 ms`; under 10 ms keeps a decimal (`3.4 ms`).
    static func milliseconds(_ ms: Double) -> String {
        if ms < 10 { return String(format: "%.1f ms", ms) }
        return count(Int64(ms.rounded())) + " ms"
    }

    /// A mean for a summary line: `41 ms`, `1.2 s`, `3.5 min`.
    static func duration(ms: Double) -> String {
        if ms < 1_000 { return milliseconds(ms) }
        if ms < 60_000 { return trimmed(ms / 1_000) + " s" }
        if ms < 3_600_000 { return trimmed(ms / 60_000) + " min" }
        return trimmed(ms / 3_600_000) + " h"
    }

    /// `64_000_000` → `61 MB` (binary units, as `pg_size_pretty`).
    static func bytes(_ b: Int64) -> String {
        let v = Double(b)
        if v >= 1_073_741_824 { return trimmed(v / 1_073_741_824) + " GB" }
        if v >= 1_048_576 { return trimmed(v / 1_048_576) + " MB" }
        if v >= 1_024 { return trimmed(v / 1_024) + " kB" }
        return "\(b) bytes"
    }

    /// `0.384` → `38%`; under 1% keeps a decimal.
    static func percent(_ fraction: Double) -> String {
        let p = fraction * 100
        if p > 0, p < 1 { return String(format: "%.1f%%", p) }
        return "\(Int(p.rounded()))%"
    }

    /// An age: `40 minutes`, `3 hours`, `9 days`.
    static func age(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 3_600 { return plural(Int((s / 60).rounded()), "minute") }
        if s < 2 * 86_400 { return plural(Int((s / 3_600).rounded()), "hour") }
        return plural(Int((s / 86_400).rounded()), "day")
    }

    /// The age of a date seen from `now`, or `never`.
    static func since(_ date: Date?, now: Date) -> String {
        guard let date else { return "never" }
        return age(now.timeIntervalSince(date))
    }

    /// A capture window: `24 h`, `90 min`, `7 days`.
    static func window(_ seconds: TimeInterval) -> String {
        if seconds < 2 * 3_600 { return "\(Int((seconds / 60).rounded())) min" }
        if seconds < 3 * 86_400 { return "\(Int((seconds / 3_600).rounded())) h" }
        return "\(Int((seconds / 86_400).rounded())) days"
    }

    static func plural(_ n: Int, _ word: String) -> String {
        n == 1 ? "1 \(word)" : "\(n) \(word)s"
    }

    /// A SQL string literal: `o'brien` → `'o''brien'`.
    static func literal(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// `schema.name`, leaving out `public.`-less ambiguity: always qualified.
    static func qualified(_ schema: String, _ name: String) -> String {
        "\(schema).\(name)"
    }
}
