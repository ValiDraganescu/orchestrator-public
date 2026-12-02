import Foundation

/// An RPM `[epoch:]version[-release]` (Red Hat, AlmaLinux, Rocky Linux,
/// Amazon Linux), ordered the way `rpm` orders them: epoch (missing = 0),
/// then `rpmvercmp` on the version, then on the release. A side with no
/// release matches any release (rpm's own rule for a bare version).
struct RPMVersion {
    var epoch: Int
    var version: [UInt8]
    var release: [UInt8]?

    init(_ raw: String) {
        var s = Substring(raw)
        epoch = 0
        if let colon = s.firstIndex(of: ":"), let e = Int(s[..<colon]) {
            epoch = e
            s = s[s.index(after: colon)...]
        }
        if let dash = s.lastIndex(of: "-") {
            version = Array(s[..<dash].utf8)
            release = Array(s[s.index(after: dash)...].utf8)
        } else {
            version = Array(s.utf8)
            release = nil
        }
    }

    func compare(_ other: RPMVersion) -> ComparisonResult {
        if epoch != other.epoch { return epoch < other.epoch ? .orderedAscending : .orderedDescending }
        let v = RPMVersion.rpmvercmp(version, other.version)
        if v != .orderedSame { return v }
        guard let r1 = release, let r2 = other.release else { return .orderedSame }
        return RPMVersion.rpmvercmp(r1, r2)
    }

    private static func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
    private static func isAlpha(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    private static let tilde = UInt8(ascii: "~"), caret = UInt8(ascii: "^")

    /// rpm's `rpmvercmp` (lib/rpmvercmp.c): alternating digit and letter
    /// segments, separators ignored, digits beat letters, `~` sorts before
    /// anything (even the end), `^` after the end but before anything else.
    static func rpmvercmp(_ a: [UInt8], _ b: [UInt8]) -> ComparisonResult {
        if a == b { return .orderedSame }
        var i = 0, j = 0
        func at(_ s: [UInt8], _ k: Int) -> UInt8? { k < s.count ? s[k] : nil }
        while i < a.count || j < b.count {
            while let c = at(a, i), !isDigit(c), !isAlpha(c), c != tilde, c != caret { i += 1 }
            while let c = at(b, j), !isDigit(c), !isAlpha(c), c != tilde, c != caret { j += 1 }
            let ca = at(a, i), cb = at(b, j)
            if ca == tilde || cb == tilde {
                if ca != tilde { return .orderedDescending }
                if cb != tilde { return .orderedAscending }
                i += 1; j += 1
                continue
            }
            if ca == caret || cb == caret {
                if ca == nil { return .orderedAscending }
                if cb == nil { return .orderedDescending }
                if ca != caret { return .orderedDescending }
                if cb != caret { return .orderedAscending }
                i += 1; j += 1
                continue
            }
            guard let first = ca, cb != nil else { break }
            let numeric = isDigit(first)
            let segmentA = i, segmentB = j
            let inSegment: (UInt8) -> Bool = numeric ? isDigit : isAlpha
            while let c = at(a, i), inSegment(c) { i += 1 }
            while let c = at(b, j), inSegment(c) { j += 1 }
            // A numeric segment beats an alphabetic one.
            if j == segmentB { return numeric ? .orderedDescending : .orderedAscending }
            var sa = Array(a[segmentA..<i]), sb = Array(b[segmentB..<j])
            if numeric {
                while sa.count > 1, sa.first == 48 { sa.removeFirst() }
                while sb.count > 1, sb.first == 48 { sb.removeFirst() }
                if sa.count != sb.count { return sa.count < sb.count ? .orderedAscending : .orderedDescending }
            }
            if sa != sb { return sa.lexicographicallyPrecedes(sb) ? .orderedAscending : .orderedDescending }
        }
        if i >= a.count && j >= b.count { return .orderedSame }
        return i < a.count ? .orderedDescending : .orderedAscending
    }
}
