import Foundation

// The inventory side of CVE Watch (spec §8, §8b): everything that turns a
// checkout or this Mac into `[InventoryItem]`. Parsers are pure functions
// over file text; the scanner, watcher and readers around them do the I/O.

/// One thing that went wrong while building an inventory, without failing
/// the rest of it: a lockfile that didn't parse, a Docker image that could
/// not be read, an RPM-based image that v1 skips.
public struct InventoryProblem: Hashable, Sendable, CustomStringConvertible {
    /// The file or source it concerns (`worker/go.mod`, `docker image postgres:18`).
    public var source: String
    public var message: String

    public init(source: String, message: String) {
        self.source = source
        self.message = message
    }

    public var description: String { "\(source): \(message)" }
}

/// Thrown by a parser when the text isn't the format it expected. The
/// scanner turns it into an `InventoryProblem` for that file.
public struct LockfileParseError: Error, CustomStringConvertible, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// The scope and source every item of one parse shares, plus the one place
/// an item is built so every parser spells `direct` and `depPath` the same.
public struct ParseContext: Sendable {
    public var scope: InventoryScope
    public var source: String

    public init(scope: InventoryScope, source: String) {
        self.scope = scope
        self.source = source
    }

    public func item(_ ecosystem: Ecosystem, _ name: String, _ version: String,
                     direct: Bool = false, depPath: [String]? = nil) -> InventoryItem {
        InventoryItem(scope: scope, source: source, ecosystem: ecosystem, name: name, version: version,
                      direct: direct, depPath: depPath.flatMap { $0.isEmpty ? nil : $0.joined(separator: " › ") })
    }

    /// A throwaway context for parsers that are called for their package
    /// list only (tests, the `direct` manifest readers).
    public static let detached = ParseContext(scope: .thisMac, source: "")
}

/// Every file the scanner looks for, with its parser's ecosystem and the
/// manifest(s) read next to it for `direct`.
public enum LockfileKind: String, CaseIterable, Sendable {
    case pnpm, npm, yarn, bun
    case swiftPackage
    case goMod
    case cargo
    case uv, poetry, requirements
    case gemfile
    case composer
    case dockerfile
    case compose

    /// Matches a file name (not a path) to the format that reads it.
    public static func match(fileName: String) -> LockfileKind? {
        switch fileName {
        case "pnpm-lock.yaml": return .pnpm
        case "package-lock.json", "npm-shrinkwrap.json": return .npm
        case "yarn.lock": return .yarn
        case "bun.lock": return .bun
        case "Package.resolved": return .swiftPackage
        case "go.mod": return .goMod
        case "Cargo.lock": return .cargo
        case "uv.lock": return .uv
        case "poetry.lock": return .poetry
        case "Gemfile.lock": return .gemfile
        case "composer.lock": return .composer
        default: break
        }
        if fileName.hasPrefix("requirements") && fileName.hasSuffix(".txt") { return .requirements }
        if fileName == "Dockerfile" || fileName.hasPrefix("Dockerfile.") || fileName.hasSuffix(".Dockerfile") { return .dockerfile }
        if isComposeFileName(fileName) { return .compose }
        return nil
    }

    static func isComposeFileName(_ name: String) -> Bool {
        guard name.hasSuffix(".yml") || name.hasSuffix(".yaml") else { return false }
        return name.hasPrefix("compose") || name.hasPrefix("docker-compose")
    }

    /// Manifest file names read beside the lockfile for `direct`, first
    /// found wins. Empty when the format has none (Package.resolved,
    /// go.mod, requirements, Docker).
    public var manifestFileNames: [String] {
        switch self {
        case .pnpm, .npm, .yarn, .bun: return ["package.json"]
        case .cargo: return ["Cargo.toml"]
        case .uv, .poetry: return ["pyproject.toml"]
        case .gemfile: return ["Gemfile", "gems.rb"]
        case .composer: return ["composer.json"]
        case .swiftPackage, .goMod, .requirements, .dockerfile, .compose: return []
        }
    }

    public var ecosystem: Ecosystem {
        switch self {
        case .pnpm, .npm, .yarn, .bun: return .npm
        case .swiftPackage: return .swiftURL
        case .goMod: return .go
        case .cargo: return .crates
        case .uv, .poetry, .requirements: return .pypi
        case .gemfile: return .rubyGems
        case .composer: return .packagist
        case .dockerfile, .compose: return .dockerImage
        }
    }

    /// FSEvents filter: every exact name plus the prefixes that match a
    /// family (`requirements*.txt`, `Dockerfile*`, `compose*.yml`).
    public static let exactFileNames: Set<String> = [
        "pnpm-lock.yaml", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "bun.lock",
        "Package.resolved", "go.mod", "Cargo.lock", "uv.lock", "poetry.lock", "Gemfile.lock", "composer.lock",
        "package.json", "Cargo.toml", "pyproject.toml", "Gemfile", "gems.rb", "composer.json",
    ]

    /// True for lockfiles, Docker files and the manifests that decide
    /// `direct` (a manifest edit changes the inventory too).
    public static func isTracked(fileName: String) -> Bool {
        exactFileNames.contains(fileName) || match(fileName: fileName) != nil
    }
}

/// Directories the scanner and the watcher never descend into (spec §8),
/// plus every hidden directory. Test fixtures (`Fixtures/`, `testdata/`,
/// …) are sample inputs, never what the project ships or runs.
public enum InventorySkips {
    public static let directoryNames: Set<String> = [
        ".git", "node_modules", ".build", "Vendor", "vendor", "Pods", "DerivedData", "target", "dist",
        "build", "out", ".next", ".venv", "venv", "__pycache__", "coverage",
        "Fixtures", "fixtures", "__fixtures__", "testdata", "test-fixtures", "__snapshots__",
    ]

    public static func skips(directoryName name: String) -> Bool {
        name.hasPrefix(".") || directoryNames.contains(name)
    }

    /// A relative path with any skipped component is outside the inventory.
    public static func skips(relativePath: String) -> Bool {
        relativePath.split(separator: "/").dropLast().contains { skips(directoryName: String($0)) }
    }
}

/// Shared small string helpers for the hand-rolled parsers.
enum ParseText {
    /// Splits into lines, dropping a trailing `\r`.
    static func lines(_ text: String) -> [Substring] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.hasSuffix("\r") ? line.dropLast() : line
        }
    }

    static func unquote(_ s: Substring) -> String { unquote(String(s)) }

    /// Strips one pair of matching single or double quotes.
    static func unquote(_ s: String) -> String {
        guard s.count >= 2, let f = s.first, let l = s.last, f == l, f == "\"" || f == "'" else { return s }
        return String(s.dropFirst().dropLast())
    }

    /// The `name` and `version` halves of `name@1.2.3` / `@scope/name@1.2.3`:
    /// the split is at the last `@` that isn't the first character.
    static func splitNameVersion(_ spec: String) -> (name: String, version: String)? {
        guard let at = spec.lastIndex(of: "@"), at != spec.startIndex else { return nil }
        let name = String(spec[..<at])
        let version = String(spec[spec.index(after: at)...])
        guard !name.isEmpty, !version.isEmpty else { return nil }
        return (name, version)
    }

    /// Leading whitespace count (spaces; a tab counts as one).
    static func indent(_ line: Substring) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.count
    }

    /// A PEP 503 / PyPI name: lowercase, runs of `-_.` folded to `-`.
    static func normalizePyPIName(_ name: String) -> String {
        var out = ""
        var lastDash = false
        for ch in name.lowercased() {
            if ch == "-" || ch == "_" || ch == "." {
                if !lastDash { out.append("-") }
                lastDash = true
            } else {
                out.append(ch)
                lastDash = false
            }
        }
        return out
    }
}
