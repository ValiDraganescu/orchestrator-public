import Foundation
import SwiftTreeSitter

/// What code navigation knows about a language's syntax tree: which nodes
/// are names, which open a local scope, and its `navigation.scm` query
/// (what declares a name). Languages without one (JSON, YAML, Markdown…)
/// still get file paths (`ImportResolver`), not symbols.
struct NavigationLanguage: Sendable {
    let language: SyntaxLanguage
    /// Node types that are a name: what a click lands on and what a usage is.
    let identifierTypes: Set<String>
    /// Nodes whose body is a local scope: a definition inside one is local
    /// to it (parameters, `let`s), and shadows a global of the same name.
    let scopeTypes: Set<String>
    /// Node types of string literals whose content can name a file.
    let stringTypes: Set<String>

    static func of(_ language: SyntaxLanguage) -> NavigationLanguage? {
        table[language]
    }

    private static let jsScopes: Set<String> = [
        "function_declaration", "function_expression", "function", "arrow_function", "method_definition",
        "generator_function", "generator_function_declaration", "catch_clause",
    ]
    private static let jsIdentifiers: Set<String> = [
        "identifier", "property_identifier", "shorthand_property_identifier",
        "shorthand_property_identifier_pattern", "private_property_identifier",
    ]
    private static let jsStrings: Set<String> = ["string", "string_fragment", "template_string"]

    private static let table: [SyntaxLanguage: NavigationLanguage] = {
        let ts = NavigationLanguage(language: .typescript, identifierTypes: jsIdentifiers.union(["type_identifier"]), scopeTypes: jsScopes, stringTypes: jsStrings)
        return [
            .javascript: NavigationLanguage(language: .javascript, identifierTypes: jsIdentifiers, scopeTypes: jsScopes, stringTypes: jsStrings),
            .typescript: ts,
            .tsx: NavigationLanguage(language: .tsx, identifierTypes: ts.identifierTypes, scopeTypes: jsScopes, stringTypes: jsStrings),
            .python: NavigationLanguage(
                language: .python,
                identifierTypes: ["identifier"],
                scopeTypes: ["function_definition", "lambda"],
                stringTypes: ["string", "string_content"]
            ),
            .go: NavigationLanguage(
                language: .go,
                identifierTypes: ["identifier", "field_identifier", "type_identifier", "package_identifier"],
                scopeTypes: ["function_declaration", "method_declaration", "func_literal"],
                stringTypes: ["interpreted_string_literal", "raw_string_literal"]
            ),
            .rust: NavigationLanguage(
                language: .rust,
                identifierTypes: ["identifier", "field_identifier", "type_identifier"],
                scopeTypes: ["function_item", "closure_expression"],
                stringTypes: ["string_literal", "raw_string_literal", "string_content"]
            ),
            .swift: NavigationLanguage(
                language: .swift,
                identifierTypes: ["simple_identifier", "type_identifier"],
                scopeTypes: ["function_declaration", "lambda_literal", "init_declaration", "computed_property"],
                stringTypes: ["line_string_literal", "line_str_text", "multi_line_string_literal"]
            ),
            .bash: NavigationLanguage(
                language: .bash,
                identifierTypes: ["variable_name", "word"],
                scopeTypes: [],
                stringTypes: ["string", "raw_string", "string_content", "word"]
            ),
            .css: NavigationLanguage(language: .css, identifierTypes: [], scopeTypes: [], stringTypes: ["string_value", "plain_value"]),
            .html: NavigationLanguage(language: .html, identifierTypes: [], scopeTypes: [], stringTypes: ["attribute_value", "quoted_attribute_value"]),
        ]
    }()

    // MARK: Query

    private static let lock = NSLock()
    nonisolated(unsafe) private static var queries: [SyntaxLanguage: Query] = [:]
    nonisolated(unsafe) private static var missing: Set<SyntaxLanguage> = []

    /// The language's `navigation.scm`, compiled once; nil without one.
    func definitionsQuery() throws -> Query? {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        if let hit = Self.queries[language] { return hit }
        if Self.missing.contains(language) { return nil }
        guard let dir = SyntaxQueries.queriesDirectory(for: language),
              let data = FileManager.default.contents(atPath: dir.appendingPathComponent("navigation.scm").path) else {
            Self.missing.insert(language)
            return nil
        }
        let query = try Query(language: Language(language.tsLanguage), data: data)
        Self.queries[language] = query
        return query
    }

    /// A parser for the language; parse a `String` and node ranges are UTF-16.
    func parse(_ text: String) -> MutableTree? {
        let parser = Parser()
        guard (try? parser.setLanguage(Language(language.tsLanguage))) != nil else { return nil }
        return parser.parse(text)
    }
}
