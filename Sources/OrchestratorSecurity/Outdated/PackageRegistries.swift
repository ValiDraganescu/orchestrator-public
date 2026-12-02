import Foundation

// The latest stable release of a package, asked from its ecosystem's own
// registry (the outdated-dependency check, `Outdated/CLAUDE.md`). One
// request per package (two for a Go module, which also probes the next
// major module path), no credentials, every HTTP call through
// `HTTPFetching` and the one subprocess (`git ls-remote` for SwiftPM)
// through `ToolRunner`. The parsers are pure functions over the response,
// so a test feeds them captured bodies.

/// What a registry says the newest stable release of one package is.
public struct LatestRelease: Hashable, Codable, Sendable {
    public var ecosystem: Ecosystem
    public var name: String
    /// nil when the registry could not be read (`error` says why).
    public var latest: String?
    /// When `latest` was published, when the registry says.
    public var publishedAt: Date?
    /// A newer major lives under another name: Go's `/v2` module path.
    /// The upgrade then means changing the import path to this.
    public var movedTo: String?
    public var checkedAt: Date
    public var error: String?

    public init(ecosystem: Ecosystem, name: String, latest: String?, publishedAt: Date? = nil, movedTo: String? = nil,
                checkedAt: Date, error: String? = nil) {
        self.ecosystem = ecosystem
        self.name = name
        self.latest = latest
        self.publishedAt = publishedAt
        self.movedTo = movedTo
        self.checkedAt = checkedAt
        self.error = error
    }
}

/// `(ecosystem, name)`: one package whatever its version.
public struct PackageKey: Hashable, Codable, Sendable, Comparable {
    public var ecosystem: Ecosystem
    public var name: String
    public init(ecosystem: Ecosystem, name: String) {
        self.ecosystem = ecosystem
        self.name = name
    }
    public static func < (a: PackageKey, b: PackageKey) -> Bool {
        (a.ecosystem.rawValue, a.name) < (b.ecosystem.rawValue, b.name)
    }
}

public struct PackageRegistryClient: Sendable {
    /// The ecosystems with a registry this client reads. Distro packages,
    /// Nix, Homebrew and image tags are upgraded through their own channel
    /// (a new base image, the distro's updates), never package by package.
    public static let supported: Set<Ecosystem> = [.npm, .pypi, .crates, .go, .rubyGems, .packagist, .swiftURL]

    /// Sent to every registry (crates.io refuses a request without one).
    public static let userAgent = "Orchestrator-CVE-Watch/1 (outdated dependency check)"

    let fetcher: HTTPFetching
    /// nil: SwiftPM packages are not checked (tests without git).
    let git: ToolRunner?
    let now: @Sendable () -> Date

    public init(fetcher: HTTPFetching, git: ToolRunner? = MainBranch.gitRunner(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.fetcher = fetcher
        self.git = git
        self.now = now
    }

    /// The newest stable release; never throws: a failure is a row with
    /// `error` set, so it is retried on the next pass and shown as unknown.
    public func latest(_ key: PackageKey) async -> LatestRelease {
        do {
            switch key.ecosystem {
            case .npm: return try await npm(key)
            case .pypi: return try await pypi(key)
            case .crates: return try await crates(key)
            case .go: return try await goModule(key)
            case .rubyGems: return try await rubyGems(key)
            case .packagist: return try await packagist(key)
            case .swiftURL: return try await swiftPackage(key)
            default: return failed(key, "no registry for \(key.ecosystem.rawValue)")
            }
        } catch let e as RegistryError {
            return failed(key, e.message)
        } catch {
            return failed(key, error.localizedDescription)
        }
    }

    /// Many packages, `width` requests at a time.
    public func latest(_ keys: [PackageKey], width: Int = 6) async -> [LatestRelease] {
        var out: [LatestRelease] = []
        out.reserveCapacity(keys.count)
        var index = 0
        await withTaskGroup(of: LatestRelease.self) { group in
            while index < min(width, keys.count) {
                let key = keys[index]
                group.addTask { await self.latest(key) }
                index += 1
            }
            while let next = await group.next() {
                out.append(next)
                if index < keys.count {
                    let key = keys[index]
                    group.addTask { await self.latest(key) }
                    index += 1
                }
            }
        }
        return out
    }

    struct RegistryError: Error {
        let message: String
    }

    private func failed(_ key: PackageKey, _ message: String) -> LatestRelease {
        LatestRelease(ecosystem: key.ecosystem, name: key.name, latest: nil, checkedAt: now(), error: message)
    }

    private func found(_ key: PackageKey, _ version: String, at: Date? = nil, movedTo: String? = nil) -> LatestRelease {
        LatestRelease(ecosystem: key.ecosystem, name: key.name, latest: version, publishedAt: at, movedTo: movedTo, checkedAt: now())
    }

    /// GET `url`; 404 / 410 → nil (no such package), other non-2xx throw.
    private func get(_ url: String) async throws -> Data? {
        guard let u = URL(string: url) else { throw RegistryError(message: "bad URL \(url)") }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await fetcher.fetch(req)
        switch response.statusCode {
        case 200..<300: return data
        case 404, 410: return nil
        case 429: throw RegistryError(message: "rate limited (429)")
        default: throw RegistryError(message: "HTTP \(response.statusCode)")
        }
    }

    // MARK: npm

    private func npm(_ key: PackageKey) async throws -> LatestRelease {
        // `/latest` is the `latest` dist-tag's manifest: small, and the tag
        // is what `npm install <name>` picks.
        let path = key.name.replacingOccurrences(of: "/", with: "%2F")
        guard let data = try await get("https://registry.npmjs.org/\(path)/latest") else {
            throw RegistryError(message: "not on the npm registry")
        }
        guard let v = Self.parseNPMLatest(data) else { throw RegistryError(message: "no version in the npm reply") }
        return found(key, v)
    }

    static func parseNPMLatest(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? String
    }

    // MARK: PyPI

    private func pypi(_ key: PackageKey) async throws -> LatestRelease {
        guard let data = try await get("https://pypi.org/pypi/\(key.name)/json") else {
            throw RegistryError(message: "not on PyPI")
        }
        guard let (v, at) = Self.parsePyPI(data) else { throw RegistryError(message: "no version in the PyPI reply") }
        return found(key, v, at: at)
    }

    /// `info.version` is the newest non-pre-release; its files' upload time
    /// is the release date.
    static func parsePyPI(_ data: Data) -> (String, Date?)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = root["info"] as? [String: Any], let version = info["version"] as? String else { return nil }
        let files = (root["urls"] as? [[String: Any]]) ?? []
        let at = files.compactMap { ($0["upload_time_iso_8601"] as? String).flatMap(parseISO) }.min()
        return (version, at)
    }

    // MARK: crates.io

    private func crates(_ key: PackageKey) async throws -> LatestRelease {
        guard let data = try await get("https://crates.io/api/v1/crates/\(key.name)") else {
            throw RegistryError(message: "not on crates.io")
        }
        guard let (v, at) = Self.parseCrate(data) else { throw RegistryError(message: "no version in the crates.io reply") }
        return found(key, v, at: at)
    }

    /// `crate.max_stable_version` (yanked and pre-releases left out), its
    /// date from the `versions` list.
    static func parseCrate(_ data: Data) -> (String, Date?)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let crate = root["crate"] as? [String: Any] else { return nil }
        guard let version = (crate["max_stable_version"] as? String) ?? (crate["max_version"] as? String) else { return nil }
        let versions = (root["versions"] as? [[String: Any]]) ?? []
        let at = versions.first { ($0["num"] as? String) == version }.flatMap { ($0["created_at"] as? String).flatMap(parseISO) }
        return (version, at)
    }

    // MARK: Go

    private func goModule(_ key: PackageKey) async throws -> LatestRelease {
        guard key.name != "stdlib", key.name != "toolchain" else { throw RegistryError(message: "the Go toolchain is not a module") }
        guard let data = try await get("https://proxy.golang.org/\(Self.goEscape(key.name))/@latest") else {
            throw RegistryError(message: "not on proxy.golang.org")
        }
        guard let (v, at) = Self.parseGoLatest(data) else { throw RegistryError(message: "no version in the Go proxy reply") }
        // A new major is a new module path (`/v2`): probe the next one, then
        // keep going while each answers (v2 → v3 …, at most 5 hops).
        var newest: (module: String, version: String, at: Date?)?
        var probe = Self.goNextMajorPath(key.name)
        var hops = 0
        while let path = probe, hops < 5 {
            guard let d = try? await get("https://proxy.golang.org/\(Self.goEscape(path))/@latest"), let (nv, nat) = Self.parseGoLatest(d) else { break }
            newest = (path, nv, nat)
            probe = Self.goNextMajorPath(path)
            hops += 1
        }
        if let newest { return found(key, newest.version, at: newest.at, movedTo: newest.module) }
        return found(key, v, at: at)
    }

    static func parseGoLatest(_ data: Data) -> (String, Date?)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = root["Version"] as? String else { return nil }
        return (version, (root["Time"] as? String).flatMap(parseISO))
    }

    /// The module proxy's case encoding: `Azure` → `!azure`.
    static func goEscape(_ path: String) -> String {
        var out = ""
        for ch in path {
            if ch.isUppercase { out += "!" + ch.lowercased() } else { out.append(ch) }
        }
        return out
    }

    /// `github.com/a/b` → `github.com/a/b/v2`; `…/v3` → `…/v4`. `gopkg.in`
    /// paths carry their major in `.vN` and are left alone.
    static func goNextMajorPath(_ path: String) -> String? {
        guard !path.hasPrefix("gopkg.in/") else { return nil }
        let parts = path.split(separator: "/")
        if let last = parts.last, last.hasPrefix("v"), let n = Int(last.dropFirst()), n >= 2 {
            return parts.dropLast().joined(separator: "/") + "/v\(n + 1)"
        }
        return path + "/v2"
    }

    // MARK: RubyGems

    private func rubyGems(_ key: PackageKey) async throws -> LatestRelease {
        guard let data = try await get("https://rubygems.org/api/v1/versions/\(key.name)/latest.json") else {
            throw RegistryError(message: "not on rubygems.org")
        }
        guard let v = Self.parseRubyGemsLatest(data) else { throw RegistryError(message: "not on rubygems.org") }
        return found(key, v)
    }

    /// `{"version":"8.0.2"}`; an unknown gem answers `{"version":"unknown"}`.
    static func parseRubyGemsLatest(_ data: Data) -> String? {
        guard let v = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? String,
              v != "unknown", !v.isEmpty else { return nil }
        return v
    }

    // MARK: Packagist

    private func packagist(_ key: PackageKey) async throws -> LatestRelease {
        guard let data = try await get("https://repo.packagist.org/p2/\(key.name.lowercased()).json") else {
            throw RegistryError(message: "not on Packagist")
        }
        guard let (v, at) = Self.parsePackagist(data, name: key.name.lowercased()) else {
            throw RegistryError(message: "no stable version on Packagist")
        }
        return found(key, v, at: at)
    }

    /// The p2 file lists tagged releases newest first (dev branches live in
    /// `~dev.json`); the first one without a stability suffix wins.
    static func parsePackagist(_ data: Data, name: String) -> (String, Date?)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let packages = root["packages"] as? [String: Any],
              let list = (packages[name] ?? packages.values.first) as? [[String: Any]] else { return nil }
        for entry in list {
            guard let version = entry["version"] as? String else { continue }
            let normalized = (entry["version_normalized"] as? String) ?? version
            if normalized.contains("-") || version.lowercased().hasPrefix("dev-") { continue }
            return (version, (entry["time"] as? String).flatMap(parseISO))
        }
        return nil
    }

    // MARK: SwiftPM

    private func swiftPackage(_ key: PackageKey) async throws -> LatestRelease {
        guard let git, let exe = git.locate("git") else { throw RegistryError(message: "git not found") }
        let out = try await git.run(exe, ["ls-remote", "--tags", "--refs", key.name], label: "ls-remote-tags", timeout: 30)
        guard out.ok else {
            throw RegistryError(message: out.timedOut ? "git ls-remote timed out" : "git ls-remote failed: \(out.logTail.suffix(200))")
        }
        guard let v = Self.newestTag(fromLsRemote: out.text) else { throw RegistryError(message: "no release tags") }
        return found(key, v)
    }

    /// The highest semver-shaped tag without a pre-release part, as the tag
    /// is spelled minus a leading `v` (Package.resolved records `1.2.3`).
    static func newestTag(fromLsRemote text: String) -> String? {
        var best: String?
        for line in text.split(separator: "\n") {
            guard let ref = line.split(separator: "\t").last, ref.hasPrefix("refs/tags/") else { continue }
            var tag = String(ref.dropFirst("refs/tags/".count))
            if tag.hasPrefix("v") || tag.hasPrefix("V") { tag.removeFirst() }
            guard tag.first?.isNumber == true, tag.split(separator: ".").count >= 2,
                  tag.allSatisfy({ $0.isNumber || $0 == "." }) else { continue }
            if best.map({ VersionCompare.isLess($0, tag, scheme: .semver) }) ?? true { best = tag }
        }
        return best
    }

    // MARK: Dates

    static func parseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        // PyPI without a zone, crates.io with microseconds: drop the fraction.
        let trimmed = s.split(separator: ".").first.map(String.init) ?? s
        return f.date(from: trimmed.hasSuffix("Z") ? trimmed : trimmed + "Z")
    }
}
