import Foundation
import SwiftTreeSitter

/// Builds (once per language) the tree-sitter configuration the
/// highlighter runs: the grammar plus our copy of its `highlights.scm`
/// and, where it has one, `injections.scm`.
///
/// The queries live in `Resources/syntax-queries/<language>/`, copied from
/// each pinned grammar (TypeScript / TSX prepend the JavaScript ones, as
/// their `tree-sitter.json` does). The .app carries them in
/// `Contents/Resources/syntax-queries` (Makefile); `swift run` and tests
/// read them through `Bundle.module`.
public enum SyntaxQueries {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [SyntaxLanguage: LanguageConfiguration] = [:]

    public enum LoadError: Error, CustomStringConvertible {
        case missingQueries(SyntaxLanguage)
        public var description: String {
            switch self {
            case .missingQueries(let language): return "no highlight queries bundled for \(language.rawValue)"
            }
        }
    }

    public static func configuration(for language: SyntaxLanguage) throws -> LanguageConfiguration {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[language] { return hit }
        guard let dir = queriesDirectory(for: language) else { throw LoadError.missingQueries(language) }
        let tsLanguage = Language(language.tsLanguage)
        var queries: [Query.Definition: Query] = [:]
        for definition in [Query.Definition.highlights, .injections] {
            let url = dir.appendingPathComponent(definition.filename)
            guard let data = FileManager.default.contents(atPath: url.path) else { continue }
            queries[definition] = try Query(language: tsLanguage, data: data)
        }
        guard queries[.highlights] != nil else { throw LoadError.missingQueries(language) }
        let config = LanguageConfiguration(tsLanguage, name: language.rawValue, queries: queries)
        cache[language] = config
        return config
    }

    static func queriesDirectory(for language: SyntaxLanguage) -> URL? {
        let relative = "syntax-queries/" + language.rawValue
        // The .app's copy first. `Bundle.module` only after a miss: its
        // accessor traps when the SwiftPM bundle isn't there, as in the .app.
        if let url = Bundle.main.resourceURL?.appendingPathComponent(relative, isDirectory: true),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let url = Bundle.module.resourceURL?.appendingPathComponent(relative, isDirectory: true)
        return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }
}
