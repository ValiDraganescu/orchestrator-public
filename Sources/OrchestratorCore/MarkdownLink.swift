import Foundation

/// Where a link clicked in rendered Markdown goes. Pure, so the preview's
/// click handling is testable: `[x](https://…)` opens in the browser,
/// `[x](#usage)` scrolls the page, `[x](glossary.md#client)` opens that file
/// (relative to the Markdown file's folder) at that heading.
public enum MarkdownLink: Equatable, Sendable {
    /// A URL with a scheme: the browser, Mail, …
    case external(URL)
    /// `#heading` on the same page (already decoded, without the `#`).
    case anchor(String)
    /// A file on disk, with the heading to land on.
    case file(path: String, anchor: String?)

    /// `href` as written in the Markdown; `directory` is the folder of the
    /// file it's in (nil when the text has no file: relative links go nowhere).
    public static func resolve(_ href: String, relativeTo directory: String?) -> MarkdownLink? {
        let href = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty else { return nil }
        if href.hasPrefix("#") {
            let anchor = decode(String(href.dropFirst()))
            return anchor.isEmpty ? nil : .anchor(anchor)
        }
        if hasScheme(href) {
            guard let url = URL(string: href) ?? href.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:)) else { return nil }
            if url.isFileURL { return .file(path: url.standardizedFileURL.path, anchor: url.fragment.map(decode).flatMap { $0.isEmpty ? nil : $0 }) }
            return .external(url)
        }
        if href.hasPrefix("//") { return URL(string: "https:" + href).map { .external($0) } }
        var rest = href
        var anchor: String?
        if let hash = rest.firstIndex(of: "#") {
            let fragment = decode(String(rest[rest.index(after: hash)...]))
            anchor = fragment.isEmpty ? nil : fragment
            rest = String(rest[..<hash])
        }
        if let query = rest.firstIndex(of: "?") { rest = String(rest[..<query]) }
        let relative = decode(rest)
        guard !relative.isEmpty else { return anchor.map { .anchor($0) } }
        let path: String
        if relative.hasPrefix("/") {
            path = relative
        } else if relative.hasPrefix("~/") {
            path = (relative as NSString).expandingTildeInPath
        } else {
            guard let directory else { return nil }
            path = (directory as NSString).appendingPathComponent(relative)
        }
        return .file(path: (path as NSString).standardizingPath, anchor: anchor)
    }

    private static func hasScheme(_ href: String) -> Bool {
        guard let colon = href.firstIndex(of: ":") else { return false }
        let scheme = href[..<colon]
        // RFC 3986: a letter, then letters, digits, `+`, `-`, `.`.
        guard let first = scheme.first, first.isLetter else { return false }
        return scheme.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
    }

    private static func decode(_ s: String) -> String {
        s.removingPercentEncoding ?? s
    }
}
