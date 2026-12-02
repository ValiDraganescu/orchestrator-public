import Foundation
import SwiftTreeSitter

/// One place in the result list: a declaration or a usage.
public struct NavigationHit: Identifiable, Equatable, Sendable {
    public var id: String { "\(path):\(utf16Offset)" }
    /// Absolute.
    public let path: String
    /// Relative to the checkout (what the list shows).
    public let relativePath: String
    /// 1-based.
    public let line: Int
    /// The name inside its line, in UTF-16 units (what `EditorJump` takes).
    public let utf16Column: Int
    public let utf16Length: Int
    /// The line, trimmed, with the name at `previewMatch`.
    public let preview: String
    public let previewMatch: NSRange
    /// `function`, `class`… for a declaration; nil for a usage.
    public let kind: String?
    let utf16Offset: Int
}

public struct NavigationResult: Equatable, Sendable {
    public let name: String
    public var declarations: [NavigationHit]
    public var usages: [NavigationHit]
    /// A parameter or a local: searched in its scope only.
    public let isLocal: Bool
    /// Hit the usage cap; more exist.
    public var truncated: Bool
    public var filesSearched: Int
    public var milliseconds: Int
}

/// What a ⌘-click (or ⌘B at the caret) is on.
public enum NavigationTarget: Equatable, Sendable {
    /// An import, a file name in a string or a comment: open it.
    case file(String)
    /// A name: list its declarations and usages.
    case symbol(SymbolQuery)
    /// A path or import that names nothing on disk (shown in the popover).
    case unresolved(String)
    case nothing
}

public struct SymbolQuery: Equatable, Sendable {
    public let name: String
    let language: SyntaxLanguage
    let filePath: String
    let clickRange: NSRange
    /// A local's own declaration and scope (in `filePath`); nil = global.
    let local: SymbolDefinition?
    /// The module the name was imported from in `filePath`, if it was.
    let importSpec: String?
}

/// JetBrains-style code navigation over the checkout, search-based like
/// GitHub's: tree-sitter parses (`navigation.scm` per language) say what
/// declares a name and where a name is written; the checkout's file index
/// says where to look; imports narrow it when they resolve. No language
/// server, so it works the moment a file opens, for every language with a
/// query, at the price of name-based (not type-based) matching. All of it
/// runs off the main actor.
public enum CodeNavigator {
    /// Usages listed before the result says "more".
    static let maxUsages = 2000
    static let maxFileBytes = 2_000_000

    // MARK: What was clicked

    public static func target(at offset: Int, in text: String, path: String, root: String, files: [String]) -> NavigationTarget {
        let resolver = ImportResolver(root: root, files: files)
        let ns = text as NSString
        guard offset >= 0, offset <= ns.length else { return .nothing }
        if let language = SyntaxLanguage.detect(path: path), let nav = NavigationLanguage.of(language), let tree = nav.parse(text), let root = tree.rootNode {
            if let target = structuredTarget(at: offset, ns: ns, text: text, tree: tree, root: root, nav: nav, path: path, resolver: resolver) {
                return target
            }
        }
        if let token = pathToken(at: offset, in: ns) {
            if let file = resolver.resolvePath(token, from: path) { return .file(file) }
        }
        return .nothing
    }

    private static func structuredTarget(
        at offset: Int, ns: NSString, text: String, tree: MutableTree, root: Node,
        nav: NavigationLanguage, path: String, resolver: ImportResolver
    ) -> NavigationTarget? {
        guard var node = node(at: offset, in: root, ns: ns) else { return nil }
        let type = node.nodeType ?? ""

        // A string: an import specifier, else maybe a path.
        if nav.stringTypes.contains(type) || nav.stringTypes.contains(node.parent?.nodeType ?? "") {
            if !nav.stringTypes.contains(type) || type.hasSuffix("fragment") || type.hasSuffix("content") || type == "line_str_text",
               let parent = node.parent, nav.stringTypes.contains(parent.nodeType ?? "") {
                node = parent
            }
            let spec = SourceFacts.stringContent(node, ns: ns) ?? ns.substring(with: node.range)
            if isImportContext(node, ns: ns, nav: nav) {
                if let file = resolver.resolveImport(spec, from: path, language: nav.language) { return .file(file) }
                return .unresolved(spec)
            }
            if let file = resolver.resolvePath(spec, from: path) { return .file(file) }
            if let token = pathToken(at: offset, in: ns), let file = resolver.resolvePath(token, from: path) { return .file(file) }
            return looksLikePath(spec) ? .unresolved(spec) : .nothing
        }

        // Comments: a path written in one.
        if type.contains("comment") { return nil }

        guard nav.identifierTypes.contains(type) else { return nil }

        // Python `import a.b` / `from a.b import c` on the module; Rust `mod x;`.
        if let module = pythonModule(containing: node, ns: ns, nav: nav) {
            if let file = resolver.resolveImport(module, from: path, language: .python) { return .file(file) }
            return .unresolved(module)
        }
        if nav.language == .rust, let parent = node.parent, parent.nodeType == "mod_item", parent.child(byFieldName: "body") == nil {
            let name = ns.substring(with: node.range)
            if let file = resolver.resolveImport(name, from: path, language: .rust) { return .file(file) }
        }
        if nav.language == .bash, node.nodeType == "word", node.parent?.nodeType != "command_name", node.parent?.nodeType != "function_definition" {
            // An argument: a path, not a name.
            return nil
        }

        let range = node.range
        let name = ns.substring(with: range)
        let facts = SourceFacts.analyze(text, tree: tree, language: nav, name: name)
        let local = facts.shadowing(range)
        return .symbol(SymbolQuery(
            name: name, language: nav.language, filePath: path, clickRange: range,
            local: local, importSpec: local == nil ? facts.imports[name] : nil
        ))
    }

    /// The smallest named node at a UTF-16 offset; a click just past a
    /// word's end still counts as on it.
    private static func node(at offset: Int, in root: Node, ns: NSString) -> Node? {
        for probe in [offset, offset - 1] where probe >= 0 && probe < ns.length {
            let byte = UInt32(probe * 2)
            guard let found = root.descendant(in: byte..<(byte + 2)) else { continue }
            if found.isNamed, found.range.length > 0 { return found }
            if let parent = found.parent, parent.isNamed, parent.nodeType != root.nodeType { return parent }
        }
        return nil
    }

    private static func isImportContext(_ node: Node, ns: NSString, nav: NavigationLanguage) -> Bool {
        var current: Node? = node.parent
        var depth = 0
        while let n = current, depth < 6 {
            switch n.nodeType {
            case "import_statement", "export_statement", "import_spec", "import_declaration", "import_require_clause":
                return true
            case "call_expression":
                if let fn = n.child(byFieldName: "function") {
                    let callee = ns.substring(with: fn.range)
                    if callee == "require" || callee == "import" || callee.hasSuffix("require.resolve") { return true }
                }
                return false
            default:
                break
            }
            current = n.parent
            depth += 1
        }
        return false
    }

    private static func pythonModule(containing node: Node, ns: NSString, nav: NavigationLanguage) -> String? {
        guard nav.language == .python, let dotted = node.parent, dotted.nodeType == "dotted_name" || dotted.nodeType == "relative_import" else { return nil }
        var moduleNode = dotted
        if let up = dotted.parent, up.nodeType == "relative_import" { moduleNode = up }
        guard let statement = moduleNode.parent else { return nil }
        switch statement.nodeType {
        case "import_from_statement":
            guard statement.child(byFieldName: "module_name")?.range == moduleNode.range else { return nil }
            return ns.substring(with: moduleNode.range)
        case "import_statement":
            return ns.substring(with: moduleNode.range)
        case "aliased_import":
            return statement.parent?.nodeType == "import_statement" ? ns.substring(with: moduleNode.range) : nil
        default:
            return nil
        }
    }

    /// The path-like run of characters around an offset (`src/a.ts`,
    /// `./x/y.json:42`), when it looks like a path at all.
    static func pathToken(at offset: Int, in ns: NSString) -> String? {
        pathTokenRange(at: offset, in: ns).map { ns.substring(with: $0) }
    }

    static func pathTokenRange(at offset: Int, in ns: NSString) -> NSRange? {
        func isPathChar(_ c: unichar) -> Bool {
            guard let scalar = Unicode.Scalar(c) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || "_./@~+-:$%".unicodeScalars.contains(scalar)
        }
        guard let range = run(at: offset, in: ns, where: isPathChar) else { return nil }
        var token = ns.substring(with: range)
        var length = range.length
        while let last = token.last, ".:,".contains(last) { token.removeLast(); length -= 1 }
        return looksLikePath(token) ? NSRange(location: range.location, length: length) : nil
    }

    /// The identifier (letters, digits, `_`, `$`) around an offset.
    static func wordRange(at offset: Int, in ns: NSString) -> NSRange? {
        run(at: offset, in: ns) { c in
            guard let scalar = Unicode.Scalar(c) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || c == 0x5F || c == 0x24
        }
    }

    /// What ⌘-hover underlines: a path when the text there is one, else the word.
    public static func hoverRange(at offset: Int, in text: String) -> NSRange? {
        let ns = text as NSString
        return pathTokenRange(at: offset, in: ns) ?? wordRange(at: offset, in: ns)
    }

    private static func run(at offset: Int, in ns: NSString, where matches: (unichar) -> Bool) -> NSRange? {
        guard ns.length > 0, offset >= 0 else { return nil }
        var start = min(offset, ns.length - 1)
        if !matches(ns.character(at: start)), start > 0 { start -= 1 }
        guard matches(ns.character(at: start)) else { return nil }
        var end = start
        while start > 0, matches(ns.character(at: start - 1)) { start -= 1 }
        while end < ns.length, matches(ns.character(at: end)) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    static func looksLikePath(_ s: String) -> Bool {
        guard s.count >= 3, !s.contains("://") else { return false }
        if s.contains("/") { return true }
        // `name.ext` with a short alphabetic extension.
        let ext = (s as NSString).pathExtension
        return !ext.isEmpty && ext.count <= 6 && ext.allSatisfy(\.isLetter) && !(s as NSString).deletingPathExtension.isEmpty
    }

    // MARK: Search

    /// Declarations and usages of a name across the checkout.
    public static func search(_ query: SymbolQuery, text: String, root: String, files: [String], isCancelled: @Sendable () -> Bool = { false }) -> NavigationResult {
        let started = Date()
        if let local = query.local {
            var result = searchLocal(query, local: local, text: text, root: root)
            result.milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            return result
        }
        let family = query.language.navigationFamily
        var paths = files
            .map { (root as NSString).appendingPathComponent($0) }
            .filter { SyntaxLanguage.detect(path: $0).map(family.contains) ?? false }
        if !paths.contains(query.filePath) { paths.append(query.filePath) }

        let needle = Array(query.name.utf8)
        let lock = NSLock()
        var parsed: [String: (facts: SourceFacts, text: NSString)] = [:]
        let chunk = 32
        let chunks = stride(from: 0, to: paths.count, by: chunk).map { Array(paths[$0..<min($0 + chunk, paths.count)]) }
        DispatchQueue.concurrentPerform(iterations: chunks.count) { i in
            for path in chunks[i] {
                if isCancelled() { return }
                // The open file's unsaved text, not the disk.
                let source: String
                if path == query.filePath {
                    source = text
                } else {
                    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
                          data.count <= maxFileBytes, containsWord(needle, in: data),
                          let decoded = String(data: data, encoding: .utf8) else { continue }
                    source = decoded
                }
                guard let language = SyntaxLanguage.detect(path: path), let nav = NavigationLanguage.of(language),
                      let tree = nav.parse(source) else { continue }
                let facts = SourceFacts.analyze(source, tree: tree, language: nav, name: query.name)
                guard !facts.occurrences.isEmpty || !facts.definitions.isEmpty else { continue }
                lock.lock()
                parsed[path] = (facts, source as NSString)
                lock.unlock()
            }
        }

        // Declarations: file-level and members, everywhere; narrowed to the
        // module the name was imported from when that module declares it.
        var declarations: [(path: String, def: SymbolDefinition)] = []
        for (path, entry) in parsed {
            for def in entry.facts.definitions where !def.isLocal { declarations.append((path, def)) }
        }
        let resolver = ImportResolver(root: root, files: files)
        if let spec = query.importSpec,
           let module = resolver.resolveImport(spec, from: query.filePath, language: query.language) {
            let fromModule = declarations.filter { $0.path == module }
            if !fromModule.isEmpty { declarations = fromModule }
        }
        let declared = Set(declarations.map { "\($0.path):\($0.def.nameRange.location)" })
        let declaringFiles = Set(declarations.map(\.path))

        // A JS/TS module-level declaration that is exported reaches other
        // files only through an import: skip files that never import it.
        let exportedModuleSymbol = query.language.isJavaScriptFamily && !declarations.isEmpty
            && declarations.allSatisfy { decl in
                !decl.def.isMember && (parsed[decl.path].map { lineText(of: decl.def.nameRange.location, in: $0.text).contains("export") } ?? false)
            }

        var usages: [(path: String, range: NSRange)] = []
        var truncated = false
        for (path, entry) in parsed {
            if exportedModuleSymbol, !declaringFiles.contains(path),
               entry.facts.imports[query.name] == nil, entry.facts.namespaceImports.isEmpty {
                continue
            }
            for range in entry.facts.occurrences {
                if declared.contains("\(path):\(range.location)") { continue }
                // Inside a scope that declares its own `name`: another symbol.
                if entry.facts.shadowing(range) != nil { continue }
                usages.append((path, range))
            }
        }
        if usages.count > maxUsages {
            truncated = true
        }

        let current = query.filePath
        let currentDir = (current as NSString).deletingLastPathComponent
        func rank(_ path: String) -> (Int, Int, String) {
            (path == current ? 0 : 1, -commonPrefix(path, currentDir), path)
        }
        let sortedDecls = declarations.sorted { rank($0.path) < rank($1.path) || (rank($0.path) == rank($1.path) && $0.def.nameRange.location < $1.def.nameRange.location) }
        let sortedUsages = usages.sorted { rank($0.path) < rank($1.path) || (rank($0.path) == rank($1.path) && $0.range.location < $1.range.location) }.prefix(maxUsages)

        var lineCache: [String: [Int]] = [:]
        func hit(_ path: String, _ range: NSRange, kind: String?) -> NavigationHit? {
            guard let text = parsed[path]?.text else { return nil }
            let starts = lineCache[path] ?? lineStarts(text)
            lineCache[path] = starts
            return makeHit(path: path, root: root, text: text, starts: starts, range: range, kind: kind)
        }
        return NavigationResult(
            name: query.name,
            declarations: sortedDecls.compactMap { hit($0.path, $0.def.nameRange, kind: $0.def.kind) },
            usages: sortedUsages.compactMap { hit($0.path, $0.range, kind: nil) },
            isLocal: false,
            truncated: truncated,
            filesSearched: paths.count,
            milliseconds: Int(Date().timeIntervalSince(started) * 1000)
        )
    }

    private static func searchLocal(_ query: SymbolQuery, local: SymbolDefinition, text: String, root: String) -> NavigationResult {
        let ns = text as NSString
        var usages: [NSRange] = []
        if let nav = NavigationLanguage.of(query.language), let tree = nav.parse(text) {
            let facts = SourceFacts.analyze(text, tree: tree, language: nav, name: query.name)
            usages = facts.occurrences.filter { $0.location != local.nameRange.location && facts.shadowing($0) == local }
        }
        let starts = lineStarts(ns)
        let decl = makeHit(path: query.filePath, root: root, text: ns, starts: starts, range: local.nameRange, kind: local.kind)
        return NavigationResult(
            name: query.name,
            declarations: decl.map { [$0] } ?? [],
            usages: usages.compactMap { makeHit(path: query.filePath, root: root, text: ns, starts: starts, range: $0, kind: nil) },
            isLocal: true, truncated: false, filesSearched: 1, milliseconds: 0
        )
    }

    // MARK: Helpers

    /// `needle` in `data` with no identifier byte on either side.
    static func containsWord(_ needle: [UInt8], in data: Data) -> Bool {
        guard !needle.isEmpty, data.count >= needle.count else { return false }
        return data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
            guard let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            let count = buffer.count
            let first = needle[0]
            var i = 0
            while i <= count - needle.count {
                guard let found = memchr(base + i, Int32(first), count - needle.count - i + 1) else { return false }
                let at = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                if memcmp(base + at, needle, needle.count) == 0 {
                    let before = at > 0 ? base[at - 1] : 32
                    let after = at + needle.count < count ? base[at + needle.count] : 32
                    if !isIdentifierByte(before), !isIdentifierByte(after) { return true }
                }
                i = at + 1
            }
            return false
        }
    }

    @inline(__always) private static func isIdentifierByte(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95 || b == 36 || b >= 128
    }

    static func lineStarts(_ text: NSString) -> [Int] {
        var starts = [0]
        let length = text.length
        var i = 0
        while i < length {
            if text.character(at: i) == 0x0A { starts.append(i + 1) }
            i += 1
        }
        return starts
    }

    private static func lineText(of location: Int, in text: NSString) -> String {
        text.substring(with: text.lineRange(for: NSRange(location: min(location, text.length), length: 0)))
    }

    private static func makeHit(path: String, root: String, text: NSString, starts: [Int], range: NSRange, kind: String?) -> NavigationHit? {
        // Binary search the line.
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= range.location { lo = mid } else { hi = mid - 1 }
        }
        let lineStart = starts[lo]
        let lineEnd = lo + 1 < starts.count ? starts[lo + 1] : text.length
        var line = text.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart))
        while line.hasSuffix("\n") || line.hasSuffix("\r") { line.removeLast() }
        let column = range.location - lineStart
        let lineNS = line as NSString
        // Trim leading whitespace and keep the preview around the match.
        var cut = 0
        while cut < lineNS.length, cut < column, [0x20, 0x09].contains(lineNS.character(at: cut)) { cut += 1 }
        let maxBefore = 60
        var prefix = ""
        if column - cut > maxBefore {
            cut = column - maxBefore
            prefix = "…"
        }
        var preview = lineNS.substring(from: cut)
        if (preview as NSString).length > 200 { preview = (preview as NSString).substring(to: 200) + "…" }
        let relative = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
        return NavigationHit(
            path: path, relativePath: relative, line: lo + 1,
            utf16Column: column, utf16Length: range.length,
            preview: prefix + preview,
            previewMatch: NSRange(location: column - cut + (prefix as NSString).length, length: range.length),
            kind: kind, utf16Offset: range.location
        )
    }

    private static func commonPrefix(_ a: String, _ b: String) -> Int {
        zip(a.utf8, b.utf8).prefix { $0 == $1 }.count
    }
}
