import Foundation
import SwiftTreeSitter

/// One declaration of a name found by a language's `navigation.scm`.
struct SymbolDefinition: Equatable, Sendable {
    let name: String
    /// `function`, `class`, `variable`, `parameter`… (the capture's suffix).
    let kind: String
    /// The declared identifier, in UTF-16 units of the file.
    let nameRange: NSRange
    /// The function (or other scope node) it is local to; nil = file level,
    /// a class member, an object key: reachable from other files.
    let scope: NSRange?

    var isLocal: Bool { scope != nil }

    /// Kinds that belong to a type or object rather than a scope: found by
    /// member access, never shadowed, never imported by name.
    static let memberKinds: Set<String> = ["property", "method", "member"]
    var isMember: Bool { Self.memberKinds.contains(kind) }
}

/// What one parsed file says about one name: where it's declared, where
/// it's written, and which module each imported name comes from.
struct SourceFacts: Sendable {
    var definitions: [SymbolDefinition] = []
    /// Every identifier node spelled `name` (declarations included).
    var occurrences: [NSRange] = []
    /// Imported local name → module specifier (JS/TS `import`, `require`,
    /// Python `from … import`). `*` is a namespace import of the module.
    var imports: [String: String] = [:]
    var namespaceImports: [String] = []

    /// Local definitions of the name whose scope contains `range`.
    func shadowing(_ range: NSRange) -> SymbolDefinition? {
        definitions
            .filter { def in def.scope.map { NSLocationInRange(range.location, $0) } ?? false }
            .min { ($0.scope?.length ?? .max) < ($1.scope?.length ?? .max) }
    }

    static func analyze(_ text: String, tree: MutableTree, language nav: NavigationLanguage, name: String?) -> SourceFacts {
        var facts = SourceFacts()
        guard let root = tree.rootNode else { return facts }
        let ns = text as NSString
        let nameLength = name.map { ($0 as NSString).length }

        facts.definitions = definitions(in: ns, root: root, tree: tree, language: nav, name: name, nameLength: nameLength)

        walk(root) { node in
            guard let type = node.nodeType else { return }
            if nav.identifierTypes.contains(type) {
                let range = node.range
                if let nameLength, range.length != nameLength { return }
                guard NSMaxRange(range) <= ns.length else { return }
                if let name, ns.substring(with: range) != name { return }
                facts.occurrences.append(range)
            }
            switch type {
            case "import_statement" where nav.language.isJavaScriptFamily:
                collectJSImport(node, ns: ns, into: &facts)
            case "variable_declarator" where nav.language.isJavaScriptFamily:
                collectRequire(node, ns: ns, into: &facts)
            case "import_from_statement" where nav.language == .python:
                collectPythonImport(node, ns: ns, into: &facts)
            default:
                break
            }
        }
        // Several patterns can match one declaration (a `pair` that is also
        // a method): one entry per declared identifier.
        var seen = Set<Int>()
        facts.definitions = facts.definitions.filter { seen.insert($0.nameRange.location).inserted }
        return facts
    }

    /// The declarations `navigation.scm` finds, of `name` only when given.
    static func definitions(in ns: NSString, root: Node, tree: MutableTree, language nav: NavigationLanguage, name: String?, nameLength: Int?) -> [SymbolDefinition] {
        var found: [SymbolDefinition] = []
        if let query = try? nav.definitionsQuery() {
            let cursor = query.execute(node: root, in: tree)
            while let match = cursor.next() {
                guard let nameCapture = match.captures.first(where: { $0.name == "name" }),
                      let defCapture = match.captures.first(where: { $0.name?.hasPrefix("definition.") ?? false }) else { continue }
                let range = nameCapture.node.range
                guard NSMaxRange(range) <= ns.length else { continue }
                if let nameLength, range.length != nameLength { continue }
                let spelled = ns.substring(with: range)
                if let name, spelled != name { continue }
                let kind = String(defCapture.name?.dropFirst("definition.".count) ?? "symbol")
                let scope = SymbolDefinition.memberKinds.contains(kind) ? nil : scopeRange(of: defCapture.node, kind: kind, nav: nav)
                found.append(SymbolDefinition(name: spelled, kind: kind, nameRange: range, scope: scope))
            }
        }

        return found
    }

    /// The nearest enclosing scope of a definition, or nil at file level. A
    /// function's own name lives in the scope *around* it; a parameter
    /// in the function it belongs to.
    private static func scopeRange(of node: Node, kind: String, nav: NavigationLanguage) -> NSRange? {
        var current: Node? = kind == "parameter" ? node : node.parent
        while let candidate = current {
            if let type = candidate.nodeType, nav.scopeTypes.contains(type) { return candidate.range }
            current = candidate.parent
        }
        return nil
    }

    static func walk(_ node: Node, _ visit: (Node) -> Void) {
        let cursor = node.treeCursor
        var descending = true
        while true {
            if descending, let current = cursor.currentNode { visit(current) }
            if descending, cursor.goToFirstChild() { continue }
            if cursor.gotoNextSibling() { descending = true; continue }
            guard cursor.gotoParent() else { return }
            descending = false
        }
    }

    // MARK: Imports

    static func stringContent(_ node: Node, ns: NSString) -> String? {
        let raw = ns.substring(with: node.range)
        guard raw.count >= 2, let first = raw.first, "'\"`".contains(first), raw.last == first else { return nil }
        return String(raw.dropFirst().dropLast())
    }

    private static func collectJSImport(_ node: Node, ns: NSString, into facts: inout SourceFacts) {
        guard let source = node.child(byFieldName: "source"), let spec = stringContent(source, ns: ns) else { return }
        walk(node) { child in
            switch child.nodeType {
            case "import_specifier":
                let local = child.child(byFieldName: "alias") ?? child.child(byFieldName: "name")
                if let local { facts.imports[ns.substring(with: local.range)] = spec }
            case "import_clause":
                // A default import is the clause's direct identifier.
                for i in 0..<child.childCount {
                    if let c = child.child(at: i), c.nodeType == "identifier" {
                        facts.imports[ns.substring(with: c.range)] = spec
                    }
                }
            case "namespace_import":
                for i in 0..<child.childCount {
                    if let c = child.child(at: i), c.nodeType == "identifier" {
                        facts.imports[ns.substring(with: c.range)] = spec
                        facts.namespaceImports.append(spec)
                    }
                }
            default:
                break
            }
        }
    }

    /// `const x = require('y')` / `const { a, b } = require('y')`.
    private static func collectRequire(_ node: Node, ns: NSString, into facts: inout SourceFacts) {
        guard let value = node.child(byFieldName: "value"), value.nodeType == "call_expression",
              let fn = value.child(byFieldName: "function"), ns.substring(with: fn.range) == "require",
              let args = value.child(byFieldName: "arguments"), let arg = args.namedChild(at: 0),
              let spec = stringContent(arg, ns: ns),
              let pattern = node.child(byFieldName: "name") else { return }
        if pattern.nodeType == "identifier" {
            facts.imports[ns.substring(with: pattern.range)] = spec
            facts.namespaceImports.append(spec)
        } else {
            walk(pattern) { child in
                if child.nodeType == "shorthand_property_identifier_pattern" || child.nodeType == "identifier" {
                    facts.imports[ns.substring(with: child.range)] = spec
                }
            }
        }
    }

    private static func collectPythonImport(_ node: Node, ns: NSString, into facts: inout SourceFacts) {
        guard let module = node.child(byFieldName: "module_name") else { return }
        let spec = ns.substring(with: module.range)
        for i in 0..<node.childCount {
            guard let child = node.child(at: i), node.fieldNameForChild(at: i) == "name" else { continue }
            if child.nodeType == "aliased_import", let alias = child.child(byFieldName: "alias") {
                facts.imports[ns.substring(with: alias.range)] = spec
            } else {
                let full = ns.substring(with: child.range)
                facts.imports[full.split(separator: ".").last.map(String.init) ?? full] = spec
            }
        }
    }
}

extension SyntaxLanguage {
    var isJavaScriptFamily: Bool { self == .javascript || self == .typescript || self == .tsx }

    /// Languages whose files can refer to each other's names.
    var navigationFamily: Set<SyntaxLanguage> {
        isJavaScriptFamily ? [.javascript, .typescript, .tsx] : [self]
    }
}
