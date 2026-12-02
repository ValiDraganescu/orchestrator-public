import Foundation

/// A declaration a file makes that other code can refer to: file-level
/// names, class members, object keys (not locals or parameters).
public struct ExtractedSymbol: Sendable, Codable, Equatable {
    public var name: String
    /// The `navigation.scm` capture's kind: `function`, `class`, `method`,
    /// `property`, `variable`, `type`, `interface`, `enum`…
    public var kind: String
    /// 0-based line of the name.
    public var line: Int
    public var isMember: Bool
}

/// The worktree index's view of a file: its declarations from the
/// language's `navigation.scm` (the same query ⌘-click uses).
public enum SymbolExtractor {
    /// Languages with a declarations query.
    public static func supports(_ language: SyntaxLanguage) -> Bool {
        (try? NavigationLanguage.of(language)?.definitionsQuery()) != nil
    }

    /// Parses `text` and returns its non-local declarations; nil when the
    /// language has no query. Call off the main actor.
    public static func symbols(in text: String, language: SyntaxLanguage) -> [ExtractedSymbol]? {
        guard let nav = NavigationLanguage.of(language), (try? nav.definitionsQuery()) != nil,
              let tree = nav.parse(text), let root = tree.rootNode else { return nil }
        let ns = text as NSString
        let found = SourceFacts.definitions(in: ns, root: root, tree: tree, language: nav, name: nil, nameLength: nil)
        var lineStarts: [Int] = [0]
        let length = ns.length
        var buffer = [unichar](repeating: 0, count: length)
        ns.getCharacters(&buffer, range: NSRange(location: 0, length: length))
        for i in 0..<length where buffer[i] == 0x0A { lineStarts.append(i + 1) }
        func line(of offset: Int) -> Int {
            var low = 0, high = lineStarts.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
            }
            return low
        }
        var seen = Set<Int>()
        var symbols: [ExtractedSymbol] = []
        for definition in found where !definition.isLocal && seen.insert(definition.nameRange.location).inserted {
            symbols.append(ExtractedSymbol(name: definition.name, kind: definition.kind,
                                           line: line(of: definition.nameRange.location), isMember: definition.isMember))
        }
        return symbols
    }
}
