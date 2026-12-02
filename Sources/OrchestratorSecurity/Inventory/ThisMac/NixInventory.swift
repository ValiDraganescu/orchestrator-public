import Foundation

/// `nix-store -qR <path>` output → `(pname, version)` pairs, the way
/// `vulnix` reads a store path: `/nix/store/<hash>-<pname>-<version>[-output]`,
/// the version being the first `-` segment that starts with a digit.
/// `.drv` paths and paths with no version segment (`source`,
/// `default-builder.sh`) are skipped, and the outputs of one derivation
/// (`-bin`, `-dev`, `-doc`, `-man`, …) fold into one `pname@version`.
public enum NixStoreParser {
    public struct Entry: Hashable, Sendable {
        public var pname: String
        public var version: String
    }

    public static func parse(_ text: String) -> [Entry] {
        var out: [Entry] = []
        var seen = Set<String>()
        for line in ParseText.lines(text) {
            let path = line.trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty, let entry = parsePath(path) else { continue }
            if seen.insert("\(entry.pname)@\(entry.version)").inserted { out.append(entry) }
        }
        return out
    }

    public static func parsePath(_ path: String) -> Entry? {
        let base = (path as NSString).lastPathComponent
        guard !base.hasSuffix(".drv") else { return nil }
        // Drop the 32-character hash.
        guard let dash = base.firstIndex(of: "-"), base.distance(from: base.startIndex, to: dash) == 32 else { return nil }
        let name = String(base[base.index(after: dash)...])
        let segments = name.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard let versionIndex = segments.indices.first(where: { i in
            i > 0 && (segments[i].first?.isNumber ?? false)
        }) else { return nil }
        let pname = segments[..<versionIndex].joined(separator: "-")
        var version = segments[versionIndex]
        // A version continues over `-` only into segments that look like
        // version parts (`2.4.7-21`, `1.0-rc1`); words after it are outputs.
        var i = versionIndex + 1
        while i < segments.count, Self.looksLikeVersionPart(segments[i]) {
            version += "-" + segments[i]
            i += 1
        }
        guard !pname.isEmpty else { return nil }
        return Entry(pname: pname, version: version)
    }

    static let outputNames: Set<String> = ["bin", "dev", "doc", "man", "lib", "out", "info", "debug", "static", "devdoc", "tests", "py", "env"]

    private static func looksLikeVersionPart(_ s: String) -> Bool {
        guard let first = s.first, !outputNames.contains(s) else { return false }
        if first.isNumber { return true }
        return s.hasPrefix("rc") || s.hasPrefix("beta") || s.hasPrefix("alpha") || s.hasPrefix("pre") || s.hasPrefix("unstable")
    }
}

/// The Nix side of This Mac: the user profile's closure, plus
/// `/run/current-system` when nix-darwin is present. `nix-command` is not
/// assumed: only `nix-store -qR`.
public struct NixInventory: Sendable {
    public var runner: ToolRunner
    /// Profile roots to query, with the `source` label each one's items get.
    public var roots: [(path: String, source: String)]

    public init(runner: ToolRunner = ToolRunner(), roots: [(path: String, source: String)]? = nil) {
        self.runner = runner
        self.roots = roots ?? [
            ("\(NSHomeDirectory())/.nix-profile", "nix profile"),
            ("/run/current-system", "nix system"),
        ]
    }

    public func collect() async -> (items: [InventoryItem], problems: [InventoryProblem]) {
        var items: [InventoryItem] = []
        var problems: [InventoryProblem] = []
        let present = roots.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !present.isEmpty else { return ([], []) }
        guard let nixStore = runner.locate("nix-store") else {
            return ([], [InventoryProblem(source: "nix", message: "nix-store not found")])
        }
        for root in present {
            do {
                let out = try await runner.run(nixStore, ["-qR", root.path], label: "nix-store-qR", timeout: 120)
                guard out.ok else {
                    problems.append(InventoryProblem(source: root.source, message: "nix-store -qR failed: \(out.logTail)"))
                    continue
                }
                let context = ParseContext(scope: .thisMac, source: root.source)
                for e in NixStoreParser.parse(out.text) {
                    items.append(context.item(.nix, e.pname, e.version))
                }
            } catch {
                problems.append(InventoryProblem(source: root.source, message: "\(error)"))
            }
        }
        return (items, problems)
    }
}
