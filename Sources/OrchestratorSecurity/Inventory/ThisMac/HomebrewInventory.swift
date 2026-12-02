import Foundation

/// `brew info --json=v2 --installed`: `formulae[]` (`name`, `installed[]`
/// with `version` and `installed_on_request`) and `casks[]` (`token`,
/// `installed` version string). Formulae a user asked for are `direct`.
public enum HomebrewInfoParser {
    public static func parse(_ text: String, context: ParseContext = ParseContext(scope: .thisMac, source: "homebrew")) throws -> [InventoryItem] {
        let obj = try JSONText.object(text)
        guard obj["formulae"] != nil || obj["casks"] != nil else { throw LockfileParseError("not brew info --json=v2 output") }
        var items: [InventoryItem] = []
        var seen = Set<String>()
        for formula in obj["formulae"] as? [[String: Any]] ?? [] {
            guard let name = formula["name"] as? String else { continue }
            for installed in formula["installed"] as? [[String: Any]] ?? [] {
                guard let version = installed["version"] as? String, !version.isEmpty else { continue }
                guard seen.insert("\(name)@\(version)").inserted else { continue }
                let onRequest = installed["installed_on_request"] as? Bool ?? false
                items.append(context.item(.homebrew, name, version, direct: onRequest))
            }
        }
        for cask in obj["casks"] as? [[String: Any]] ?? [] {
            guard let token = cask["token"] as? String, let version = cask["installed"] as? String, !version.isEmpty else { continue }
            guard seen.insert("\(token)@\(version)").inserted else { continue }
            items.append(context.item(.homebrew, token, version, direct: true, depPath: ["cask"]))
        }
        return items
    }
}

/// The Homebrew side of This Mac: nothing when `brew` doesn't resolve.
public struct HomebrewInventory: Sendable {
    public var runner: ToolRunner

    public init(runner: ToolRunner = ToolRunner()) {
        self.runner = runner
    }

    public var isInstalled: Bool { runner.locate("brew") != nil }

    public func collect() async -> (items: [InventoryItem], problems: [InventoryProblem]) {
        guard let brew = runner.locate("brew") else { return ([], []) }
        do {
            let out = try await runner.run(brew, ["info", "--json=v2", "--installed"], label: "brew-info", timeout: 120)
            guard out.ok else { return ([], [InventoryProblem(source: "homebrew", message: "brew info failed: \(out.logTail)")]) }
            return (try HomebrewInfoParser.parse(out.text), [])
        } catch {
            return ([], [InventoryProblem(source: "homebrew", message: "\(error)")])
        }
    }
}
