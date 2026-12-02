import Foundation

/// The front matter of `<docs>/project.md`: what the page server and the Project tree need.
///
///     ---
///     tokens: shared/design/tokens.css   # design tokens; none: the bundled defaults
///     serve: [docs, shared/design]       # extra folders served read-only
///     tree: tools/project-routes.mjs     # the Project tree's entry points
///     ---
///
/// Every path is relative to the main checkout. A value that can't be used is dropped with a
/// warning and its default applies, so a broken profile never stops anything.
public struct DocsProfile: Sendable, Equatable {
    public static let fileName = "project.md"

    /// The design tokens file, relative to the main checkout; nil: the bundled defaults.
    public var tokens: String?
    /// Extra folders the page server may serve, relative to the main checkout.
    public var serve: [String]
    /// The module that lists the Project tree's pages, relative to the main checkout.
    public var tree: String?
    /// Whether `project.md` was there.
    public var exists: Bool
    /// What was dropped, and why.
    public var warnings: [String]

    public init(tokens: String? = nil, serve: [String] = [], tree: String? = nil, exists: Bool = false, warnings: [String] = []) {
        self.tokens = tokens
        self.serve = serve
        self.tree = tree
        self.exists = exists
        self.warnings = warnings
    }

    /// The profile of a docs folder; a missing `project.md` gives the defaults.
    public static func load(docs: URL) -> DocsProfile {
        parse(DocsText.read(docs.appendingPathComponent(fileName)))
    }

    /// The profile in `project.md`'s text; nil is a missing file.
    public static func parse(_ text: String?) -> DocsProfile {
        guard let text else { return DocsProfile() }
        var profile = DocsProfile(exists: true)
        let (values, warnings) = frontMatter(text)
        profile.warnings = warnings
        for (key, value) in values {
            switch key {
            case "tokens", "tree":
                let raw: String? = { if case .scalar(let v) = value { return v } else { return nil } }()
                if let path = profile.inside(key, raw) {
                    if key == "tokens" { profile.tokens = path } else { profile.tree = path }
                }
            case "serve":
                let items: [String] = { switch value { case .list(let l): return l; case .scalar(let v): return [v] } }()
                profile.serve = items.compactMap { profile.inside(key, $0) }
            case "features", "knowledge", "issues", "port":
                // The Node app's keys. The layout inside the docs folder is fixed now and
                // there is no port, so they are accepted and unused.
                continue
            default:
                profile.warnings.append("project.md: unknown key \(key); ignored")
            }
        }
        return profile
    }

    /// `tokens` in a checkout.
    public func tokensURL(mainCheckout: URL) -> URL? { tokens.map { Self.resolve($0, in: mainCheckout) } }
    /// `tree` in a checkout.
    public func treeURL(mainCheckout: URL) -> URL? { tree.map { Self.resolve($0, in: mainCheckout) } }
    /// `serve` in a checkout.
    public func serveURLs(mainCheckout: URL) -> [URL] { serve.map { Self.resolve($0, in: mainCheckout) } }

    private static func resolve(_ relative: String, in root: URL) -> URL {
        relative.isEmpty ? root.standardizedFileURL : root.appendingPathComponent(relative).standardizedFileURL
    }

    // MARK: Parsing

    private enum Value { case scalar(String), list([String]) }

    private static let comment = Rx(#"(^|\s)#.*$"#)
    private static let keyValue = Rx(#"^([A-Za-z][\w-]*):\s*(.*)$"#)

    // `key: value  # comment`, where value is a scalar or a [a, b] list. Keys keep their order.
    private static func frontMatter(_ text: String) -> (values: [(String, Value)], warnings: [String]) {
        let lines = DocsText.lines(DocsText.withoutBOM(text))
        guard let first = lines.first, DocsText.trim(first) == "---" else { return ([], []) }
        guard let end = lines.dropFirst().firstIndex(of: "---") else {
            return ([], ["project.md: the front matter has no closing ---; using the defaults"])
        }
        var values: [(String, Value)] = []
        var warnings: [String] = []
        for (offset, line) in lines[1..<end].enumerated() {
            let bare = DocsText.trim(comment.replace(line, with: ""))
            if bare.isEmpty { continue }
            guard let match = keyValue.first(bare), let key = match[1] else {
                warnings.append("project.md line \(offset + 2): not \"key: value\"; ignored")
                continue
            }
            let raw = DocsText.trim(match[2] ?? "")
            let value: Value
            if raw.hasPrefix("["), raw.hasSuffix("]"), raw.count >= 2 {
                value = .list(raw.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
                    .map { DocsText.unquote(DocsText.trim(String($0))) }.filter { !$0.isEmpty })
            } else {
                value = .scalar(DocsText.unquote(raw))
            }
            // A repeated key keeps its place and takes the later value.
            if let index = values.firstIndex(where: { $0.0 == key }) { values[index].1 = value } else { values.append((key, value)) }
        }
        return (values, warnings)
    }

    // A path that stays inside the main checkout, normalised (`a/./b/../c` → `a/c`); else a warning.
    private mutating func inside(_ key: String, _ relative: String?) -> String? {
        guard let relative, !relative.isEmpty, !relative.hasPrefix("/") else {
            warnings.append("project.md: \(key) must be a path relative to the project root; ignored")
            return nil
        }
        var parts: [Substring] = []
        for part in relative.split(separator: "/") where part != "." {
            if part == ".." {
                if parts.isEmpty {
                    warnings.append("project.md: \(key) points outside the project; ignored")
                    return nil
                }
                parts.removeLast()
            } else {
                parts.append(part)
            }
        }
        return parts.joined(separator: "/")
    }
}
