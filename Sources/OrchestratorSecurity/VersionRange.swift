import Foundation

// Version comparison per ecosystem and OSV range evaluation (spec §8).
// Pure functions over strings: no I/O, no state. Every scheme is tolerant
// of the sloppy versions that lockfiles and CVE records carry (a leading
// `v`, missing components, `8.2.*`): an unparseable part never throws, it
// sorts where a careful human would put it.

/// How an ecosystem orders its versions.
public enum VersionScheme: Sendable, Equatable {
    /// semver 2.0.0 with pre-release ordering (npm, crates.io, SwiftURL,
    /// Packagist, Maven-ish).
    case semver
    /// Go modules: semver with a `v` prefix, pseudo-versions
    /// (`v0.0.0-20191109021931-daa7c04131f5`, a pre-release of the next
    /// patch) and `+incompatible` (build metadata, ignored).
    case go
    /// PEP 440: epochs, `a`/`b`/`rc` pre-releases, `.post`, `.dev`, `+local`.
    case pep440
    /// RubyGems `Gem::Version`: any segment with letters is a pre-release.
    case rubyGems
    /// dpkg's algorithm: `epoch:upstream-revision`, `~` sorts before
    /// everything (Debian and Ubuntu).
    case debian
    /// apk: `1.2.3a_rc1-r2` (pre suffixes below the release, `_p`/`_cvs`
    /// above, `-rN` package revision).
    case alpine
    /// rpm's `rpmvercmp` over `epoch:version-release` (Red Hat, AlmaLinux,
    /// Rocky Linux, Amazon Linux; `RPMVersion`).
    case rpm
    /// Dotted numbers with an optional pre-release word, for Nix store
    /// paths, Homebrew formulae and image tags.
    case generic
}

public extension Ecosystem {
    var versionScheme: VersionScheme {
        switch family {
        case "npm", "crates.io", "SwiftURL", "Packagist", "Maven", "NuGet", "Hex", "Pub": return .semver
        case "Go": return .go
        case "PyPI": return .pep440
        case "RubyGems": return .rubyGems
        case "Debian", "Ubuntu": return .debian
        case "Alpine": return .alpine
        case "Red Hat", "AlmaLinux", "Rocky Linux", "Amazon Linux": return .rpm
        default: return .generic
        }
    }
}

public enum VersionCompare {
    public static func compare(_ a: String, _ b: String, ecosystem: Ecosystem) -> ComparisonResult {
        compare(a, b, scheme: ecosystem.versionScheme)
    }

    public static func compare(_ a: String, _ b: String, scheme: VersionScheme) -> ComparisonResult {
        let a = a.trimmingCharacters(in: .whitespaces), b = b.trimmingCharacters(in: .whitespaces)
        if a == b { return .orderedSame }
        switch scheme {
        case .semver, .go: return SemverVersion(a).compare(SemverVersion(b))
        case .pep440: return PEP440Version(a).compare(PEP440Version(b))
        case .rubyGems: return RubyGemsVersion(a).compare(RubyGemsVersion(b))
        case .debian: return DebianVersion(a).compare(DebianVersion(b))
        case .alpine: return AlpineVersion(a).compare(AlpineVersion(b))
        case .rpm: return RPMVersion(a).compare(RPMVersion(b))
        case .generic: return GenericVersion(a).compare(GenericVersion(b))
        }
    }

    public static func isLess(_ a: String, _ b: String, scheme: VersionScheme) -> Bool {
        compare(a, b, scheme: scheme) == .orderedAscending
    }
    public static func isEqual(_ a: String, _ b: String, scheme: VersionScheme) -> Bool {
        compare(a, b, scheme: scheme) == .orderedSame
    }
}

// MARK: - OSV range evaluation

public extension VersionRangeSpec {
    /// Events with the versions it can be evaluated against: `.git` ranges
    /// hold commit hashes, never versions (spec §8: "GIT ranges never match
    /// by version").
    var isEvaluable: Bool { kind == .ecosystem && !events.isEmpty }

    /// OSV semantics (https://ossf.github.io/osv-schema/#affectedrangesevents-fields):
    /// a version is affected from `introduced` (inclusive; `"0"` is the
    /// beginning) until `fixed` (exclusive) or `limit` (exclusive) or
    /// `last_affected` (inclusive). Events need not be listed in order and
    /// one range may hold several intervals, so they are sorted by version
    /// and walked like a state machine: the last event at or below the
    /// version decides.
    func contains(_ version: String, scheme: VersionScheme) -> Bool {
        guard isEvaluable else { return false }
        var affected = false
        for event in sortedEvents(scheme: scheme) {
            switch event {
            case .introduced(let v):
                if v == "0" || !VersionCompare.isLess(version, v, scheme: scheme) { affected = true }
            case .fixed(let v), .limit(let v):
                if !VersionCompare.isLess(version, v, scheme: scheme) { affected = false }
            case .lastAffected(let v):
                if VersionCompare.compare(version, v, scheme: scheme) == .orderedDescending { affected = false }
            }
        }
        return affected
    }

    /// Every `fixed` version in the range, lowest first.
    var fixedVersions: [String] {
        events.compactMap { if case .fixed(let v) = $0 { return v } else { return nil } }
    }

    /// Introduced before fixed at the same version, so `introduced 1.0,
    /// fixed 1.0` leaves 1.0 unaffected; `last_affected` goes after
    /// `fixed` at the same version so the inclusive bound wins its tie.
    private func sortedEvents(scheme: VersionScheme) -> [VersionRangeSpec.Event] {
        func key(_ e: Event) -> (String, Int) {
            switch e {
            case .introduced(let v): return (v, 0)
            case .fixed(let v): return (v, 1)
            case .limit(let v): return (v, 1)
            case .lastAffected(let v): return (v, 2)
            }
        }
        return events.sorted { a, b in
            let (va, ra) = key(a), (vb, rb) = key(b)
            if va == "0" && vb != "0" { return true }
            if vb == "0" && va != "0" { return false }
            switch VersionCompare.compare(va, vb, scheme: scheme) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return ra < rb
            }
        }
    }
}

public extension AffectedPackage {
    /// A range or version list the matcher can evaluate. A CNA entry with
    /// `versions: []` and only GIT ranges has nothing usable, and matches
    /// by name only (`Finding.possible`).
    var hasUsableRange: Bool {
        !versions.isEmpty || ranges.contains(where: \.isEvaluable)
    }

    /// Whether `version` is listed as affected or falls in an affected range.
    func affects(version: String, scheme: VersionScheme) -> Bool {
        if versions.contains(where: { VersionCompare.isEqual($0, version, scheme: scheme) }) { return true }
        return ranges.contains { $0.contains(version, scheme: scheme) }
    }

    /// Ranges an ecosystem curates per release line (GHSA, OSV, a distro's
    /// own feed), as opposed to a CNA's or ADP's one range over every line.
    var isCurated: Bool { source == .osv || source == .ghsa || source == .vendor }

    /// The `fixed` event that closes the range `installed` sits in, nil when
    /// no range of this entry contains it (or the range has no fix).
    func fixInContainingRange(of installed: String, scheme: VersionScheme) -> String? {
        ranges.lazy.filter { $0.contains(installed, scheme: scheme) }
            .compactMap { r in
                r.fixedVersions.filter { VersionCompare.isLess(installed, $0, scheme: scheme) }
                    .min { VersionCompare.isLess($0, $1, scheme: scheme) }
            }
            .first
    }

    /// The lowest fixed version above `installed`: the version to bump to.
    /// Uses `fixedVersions` and the ranges' `fixed` events.
    func lowestFixed(above installed: String, scheme: VersionScheme) -> String? {
        let candidates = (fixedVersions + ranges.flatMap(\.fixedVersions))
            .filter { VersionCompare.isLess(installed, $0, scheme: scheme) }
        return candidates.min { VersionCompare.isLess($0, $1, scheme: scheme) }
    }
}

// MARK: - Shared parsing helpers

enum VersionText {
    /// Alternating runs of digits and non-digits, `"1.2a-rc"` →
    /// `["1", ".", "2", "a", "-", "rc"]` with separators dropped when asked.
    static func tokens(_ s: String, dropping separators: Set<Character> = [".", "-", "_", "+"]) -> [Substring] {
        var out: [Substring] = []
        var start = s.startIndex
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if separators.contains(c) {
                if start < i { out.append(s[start..<i]) }
                start = s.index(after: i)
            } else if start < i, c.isNumber != s[start].isNumber {
                out.append(s[start..<i])
                start = i
            }
            i = s.index(after: i)
        }
        if start < s.endIndex { out.append(s[start...]) }
        return out
    }

    static func compareInts(_ a: [Int], _ b: [Int]) -> ComparisonResult {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

// MARK: - semver (npm, crates.io, Swift, Packagist) and Go

/// semver 2.0.0 §11: numeric core, then pre-release identifiers (numeric <
/// alphanumeric, shorter prefix lower, no pre-release highest). Build
/// metadata (`+…`, Go's `+incompatible`) is ignored. A `v`/`=` prefix and
/// a short core (`1.2`) are accepted.
struct SemverVersion {
    var core: [Int]
    var prerelease: [Substring]

    init(_ raw: String) {
        var s = Substring(raw)
        while let f = s.first, f == "v" || f == "V" || f == "=" { s = s.dropFirst() }
        if let plus = s.firstIndex(of: "+") { s = s[..<plus] }
        var pre: Substring = ""
        if let dash = s.firstIndex(of: "-") {
            pre = s[s.index(after: dash)...]
            s = s[..<dash]
        }
        // `1.2.3.4` (Packagist) keeps the fourth; `1.2.3.alpha1` moves the
        // non-numeric tail into the pre-release; `1.x` reads as 1.0.
        let parts = s.split(separator: ".")
        var core: [Int] = []
        for (i, part) in parts.enumerated() {
            if let n = Int(part) { core.append(n); continue }
            if pre.isEmpty, part.contains(where: \.isLetter) {
                pre = parts[i...].joined(separator: ".")[...]
            }
            break
        }
        while core.count < 3 { core.append(0) }
        self.core = core
        self.prerelease = pre.isEmpty ? [] : pre.split(separator: ".")
    }

    func compare(_ other: SemverVersion) -> ComparisonResult {
        let c = VersionText.compareInts(core, other.core)
        if c != .orderedSame { return c }
        switch (prerelease.isEmpty, other.prerelease.isEmpty) {
        case (true, true): return .orderedSame
        case (true, false): return .orderedDescending
        case (false, true): return .orderedAscending
        case (false, false): break
        }
        for (a, b) in zip(prerelease, other.prerelease) {
            switch (Int(a), Int(b)) {
            case let (x?, y?): if x != y { return x < y ? .orderedAscending : .orderedDescending }
            case (.some, .none): return .orderedAscending
            case (.none, .some): return .orderedDescending
            case (.none, .none): if a != b { return a < b ? .orderedAscending : .orderedDescending }
            }
        }
        if prerelease.count != other.prerelease.count {
            return prerelease.count < other.prerelease.count ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }
}

// MARK: - PEP 440

/// PEP 440 ordering, as `packaging.version.Version._cmpkey` does it:
/// epoch, release (trailing zeros dropped), pre, post, dev, local.
/// https://peps.python.org/pep-0440/#summary-of-permitted-suffixes-and-relative-ordering
struct PEP440Version {
    var epoch = 0
    var release: [Int] = []
    var pre: (Int, Int)?       // (letter rank a=0 b=1 rc=2, number)
    var post: Int?
    var dev: Int?
    var local: [Substring] = []
    var parsed = true
    var raw: String

    static let pattern = try! NSRegularExpression(pattern:
        #"^v?(?:(\d+)!)?(\d+(?:\.\d+)*)(?:[-_.]?(a|b|c|rc|alpha|beta|pre|preview)[-_.]?(\d*))?(?:-(\d+)|[-_.]?(post|rev|r)[-_.]?(\d*))?(?:[-_.]?(dev)[-_.]?(\d*))?(?:\+([a-z0-9]+(?:[-_.][a-z0-9]+)*))?$"#)

    init(_ raw: String) {
        self.raw = raw
        let s = raw.lowercased().trimmingCharacters(in: .whitespaces)
        let ns = s as NSString
        guard let m = PEP440Version.pattern.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else {
            parsed = false
            release = VersionText.tokens(s).compactMap { Int($0) }
            return
        }
        func group(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        epoch = group(1).flatMap(Int.init) ?? 0
        release = (group(2) ?? "0").split(separator: ".").map { Int($0) ?? 0 }
        while release.count > 1, release.last == 0 { release.removeLast() }
        if let letter = group(3) {
            let rank: Int
            switch letter {
            case "a", "alpha": rank = 0
            case "b", "beta": rank = 1
            default: rank = 2   // c, rc, pre, preview
            }
            pre = (rank, Int(group(4) ?? "") ?? 0)
        }
        if let implicit = group(5) { post = Int(implicit) ?? 0 }
        else if group(6) != nil { post = Int(group(7) ?? "") ?? 0 }
        if group(8) != nil { dev = Int(group(9) ?? "") ?? 0 }
        if let l = group(10) { local = l.split { $0 == "." || $0 == "-" || $0 == "_" } }
    }

    func compare(_ other: PEP440Version) -> ComparisonResult {
        if epoch != other.epoch { return epoch < other.epoch ? .orderedAscending : .orderedDescending }
        let r = VersionText.compareInts(release, other.release)
        if r != .orderedSame { return r }
        // pre: a dev-only release sorts before any pre-release; no
        // pre-release sorts after every pre-release.
        func preKey(_ v: PEP440Version) -> (Int, Int, Int) {
            if let p = v.pre { return (0, p.0, p.1) }
            if v.post == nil, v.dev != nil { return (-1, 0, 0) }
            return (1, 0, 0)
        }
        let pa = preKey(self), pb = preKey(other)
        if pa != pb { return pa < pb ? .orderedAscending : .orderedDescending }
        let qa = post ?? -1, qb = other.post ?? -1
        if qa != qb { return qa < qb ? .orderedAscending : .orderedDescending }
        let da = dev ?? Int.max, db = other.dev ?? Int.max
        if da != db { return da < db ? .orderedAscending : .orderedDescending }
        // local: absent sorts lowest; numeric segments beat alphanumeric.
        for (a, b) in zip(local, other.local) {
            switch (Int(a), Int(b)) {
            case let (x?, y?): if x != y { return x < y ? .orderedAscending : .orderedDescending }
            case (.some, .none): return .orderedDescending
            case (.none, .some): return .orderedAscending
            case (.none, .none): if a != b { return a < b ? .orderedAscending : .orderedDescending }
            }
        }
        if local.count != other.local.count {
            return local.count < other.local.count ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }
}

// MARK: - RubyGems

/// `Gem::Version#<=>`: segments are the runs of digits or letters, a `-`
/// becomes `.pre.`, trailing zero segments are dropped, and a string
/// segment is less than any number (so `1.0.a < 1.0`).
/// https://github.com/rubygems/rubygems/blob/master/lib/rubygems/version.rb
struct RubyGemsVersion {
    enum Segment: Equatable { case number(Int), word(Substring) }
    var segments: [Segment]

    init(_ raw: String) {
        let s = raw.replacingOccurrences(of: "-", with: ".pre.")
        var segs: [Segment] = VersionText.tokens(s, dropping: [".", "_", "+"]).map {
            Int($0).map(Segment.number) ?? .word($0.lowercased()[...])
        }
        // Trailing zeros of every numeric run go (`1.0.0.a.0` → `1.a`).
        var out: [Segment] = []
        var run: [Segment] = []
        func flush() {
            while let last = run.last, last == .number(0) { run.removeLast() }
            out += run
            run = []
        }
        for seg in segs {
            if case .word = seg { flush(); out.append(seg) } else { run.append(seg) }
        }
        flush()
        segs = out
        segments = segs.isEmpty ? [.number(0)] : segs
    }

    func compare(_ other: RubyGemsVersion) -> ComparisonResult {
        for i in 0..<max(segments.count, other.segments.count) {
            let a = i < segments.count ? segments[i] : .number(0)
            let b = i < other.segments.count ? other.segments[i] : .number(0)
            if a == b { continue }
            switch (a, b) {
            case (.word, .number): return .orderedAscending
            case (.number, .word): return .orderedDescending
            case let (.number(x), .number(y)): return x < y ? .orderedAscending : .orderedDescending
            case let (.word(x), .word(y)): return x < y ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }
}

// MARK: - Debian / Ubuntu (dpkg)

/// deb-version(7): `[epoch:]upstream[-revision]`, each part compared by
/// alternating non-digit and digit runs; in a non-digit run letters sort
/// before non-letters and `~` sorts before everything, even the end
/// (`1.0~rc1 < 1.0`).
struct DebianVersion {
    var epoch: Int
    var upstream: Substring
    var revision: Substring

    init(_ raw: String) {
        var s = Substring(raw)
        epoch = 0
        if let colon = s.firstIndex(of: ":"), let e = Int(s[..<colon]) {
            epoch = e
            s = s[s.index(after: colon)...]
        }
        if let dash = s.lastIndex(of: "-") {
            upstream = s[..<dash]
            revision = s[s.index(after: dash)...]
        } else {
            upstream = s
            revision = ""
        }
    }

    func compare(_ other: DebianVersion) -> ComparisonResult {
        if epoch != other.epoch { return epoch < other.epoch ? .orderedAscending : .orderedDescending }
        let u = DebianVersion.verrevcmp(upstream, other.upstream)
        if u != .orderedSame { return u }
        return DebianVersion.verrevcmp(revision, other.revision)
    }

    private static func order(_ c: Character?) -> Int {
        guard let c else { return 0 }
        if c.isNumber { return 0 }
        if c.isLetter { return Int(c.asciiValue ?? 0) }
        if c == "~" { return -1 }
        return Int(c.asciiValue ?? 0) + 256
    }

    /// dpkg's `verrevcmp`.
    static func verrevcmp(_ a: Substring, _ b: Substring) -> ComparisonResult {
        var i = a.startIndex, j = b.startIndex
        while i < a.endIndex || j < b.endIndex {
            var first = 0
            while (i < a.endIndex && !a[i].isNumber) || (j < b.endIndex && !b[j].isNumber) {
                let ac = order(i < a.endIndex ? a[i] : nil), bc = order(j < b.endIndex ? b[j] : nil)
                if ac != bc { first = ac - bc; break }
                if i < a.endIndex { i = a.index(after: i) }
                if j < b.endIndex { j = b.index(after: j) }
            }
            if first != 0 { return first < 0 ? .orderedAscending : .orderedDescending }
            while i < a.endIndex, a[i] == "0" { i = a.index(after: i) }
            while j < b.endIndex, b[j] == "0" { j = b.index(after: j) }
            var diff = 0
            while i < a.endIndex, a[i].isNumber, j < b.endIndex, b[j].isNumber {
                if diff == 0 { diff = Int(a[i].asciiValue!) - Int(b[j].asciiValue!) }
                i = a.index(after: i)
                j = b.index(after: j)
            }
            if i < a.endIndex, a[i].isNumber { return .orderedDescending }
            if j < b.endIndex, b[j].isNumber { return .orderedAscending }
            if diff != 0 { return diff < 0 ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

// MARK: - Alpine (apk)

/// apk-tools version grammar: `digits(.digits)*[letter][_suffix[N]]*[-rN]`.
/// Pre suffixes (`alpha`, `beta`, `pre`, `rc`) sort below the plain
/// release, post suffixes (`cvs`, `svn`, `git`, `hg`, `p`) above it.
/// https://gitlab.alpinelinux.org/alpine/apk-tools/-/blob/master/src/version.c
struct AlpineVersion {
    var numbers: [Int] = []
    var letter: Character?
    var suffixes: [(Int, Int)] = []   // (rank, number)
    var revision = 0

    static let ranks: [String: Int] = ["alpha": -5, "beta": -4, "pre": -3, "rc": -2, "cvs": 1, "svn": 2, "git": 3, "hg": 4, "p": 5]

    init(_ raw: String) {
        var s = Substring(raw)
        if let dash = s.range(of: "-r", options: .backwards), let r = Int(s[dash.upperBound...]) {
            revision = r
            s = s[..<dash.lowerBound]
        }
        let parts = s.split(separator: "_", omittingEmptySubsequences: false)
        var head = parts.first ?? ""
        if let last = head.last, last.isLetter {
            letter = last
            head = head.dropLast()
        }
        numbers = head.split(separator: ".").map { Int($0) ?? 0 }
        for suffix in parts.dropFirst() {
            let word = suffix.prefix { $0.isLetter }
            let num = Int(suffix.dropFirst(word.count)) ?? 0
            suffixes.append((AlpineVersion.ranks[String(word)] ?? 0, num))
        }
    }

    func compare(_ other: AlpineVersion) -> ComparisonResult {
        let n = VersionText.compareInts(numbers, other.numbers)
        if n != .orderedSame { return n }
        let la = letter.map { Int($0.asciiValue ?? 0) } ?? 0, lb = other.letter.map { Int($0.asciiValue ?? 0) } ?? 0
        if la != lb { return la < lb ? .orderedAscending : .orderedDescending }
        for i in 0..<max(suffixes.count, other.suffixes.count) {
            let a = i < suffixes.count ? suffixes[i] : (0, 0)
            let b = i < other.suffixes.count ? other.suffixes[i] : (0, 0)
            if a.0 != b.0 { return a.0 < b.0 ? .orderedAscending : .orderedDescending }
            if a.1 != b.1 { return a.1 < b.1 ? .orderedAscending : .orderedDescending }
        }
        if revision != other.revision { return revision < other.revision ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }
}

// MARK: - Generic (nix, homebrew, image tags)

/// Dotted numbers compared numerically, a leading `v` ignored, a
/// pre-release word (`alpha`, `beta`, `rc`, `pre`, `dev`, `snapshot`) below
/// the bare version, any other word (`p1`, a Homebrew `_1` revision) above it.
struct GenericVersion {
    enum Token: Equatable { case number(Int), word(String) }
    var tokens: [Token]

    static let prereleaseWords: Set<String> = ["alpha", "beta", "rc", "pre", "dev", "snapshot", "a", "b", "preview", "nightly"]

    init(_ raw: String) {
        var s = Substring(raw)
        if s.first == "v" || s.first == "V", s.dropFirst().first?.isNumber == true { s = s.dropFirst() }
        tokens = VersionText.tokens(String(s)).map { Int($0).map(Token.number) ?? .word($0.lowercased()) }
    }

    func compare(_ other: GenericVersion) -> ComparisonResult {
        for i in 0..<max(tokens.count, other.tokens.count) {
            let a = i < tokens.count ? tokens[i] : nil
            let b = i < other.tokens.count ? other.tokens[i] : nil
            if a == b { continue }
            switch (a, b) {
            case let (.number(x)?, .number(y)?): return x < y ? .orderedAscending : .orderedDescending
            case let (.word(x)?, .word(y)?):
                let px = GenericVersion.prereleaseWords.contains(x), py = GenericVersion.prereleaseWords.contains(y)
                if px != py { return px ? .orderedAscending : .orderedDescending }
                return x < y ? .orderedAscending : .orderedDescending
            case (.number?, .word?): return .orderedDescending
            case (.word?, .number?): return .orderedAscending
            case let (.word(x)?, nil): return GenericVersion.prereleaseWords.contains(x) ? .orderedAscending : .orderedDescending
            case let (nil, .word(y)?): return GenericVersion.prereleaseWords.contains(y) ? .orderedDescending : .orderedAscending
            case (.number(let x)?, nil): if x != 0 { return .orderedDescending }
            case (nil, .number(let y)?): if y != 0 { return .orderedAscending }
            case (nil, nil): continue
            }
        }
        return .orderedSame
    }
}
