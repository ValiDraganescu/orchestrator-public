import Foundation

/// Web addresses in plain text, for ⌘-click in the file viewers (editor,
/// diff, CSV cells, JSON values). `NSDataDetector` finds the candidates and
/// trims trailing punctuation; only what's written as an address counts
/// (`https://…`, `http://…`, `ftp://…`, `mailto:…`, `www.…`), so a file name
/// that ends in a country TLD (`app.py`, `config.sh`) never becomes a link.
public enum LinkDetector {
    public struct Link: Equatable, Sendable {
        /// In UTF-16 units of the text searched.
        public let range: NSRange
        public let url: URL

        public init(range: NSRange, url: URL) {
            self.range = range
            self.url = url
        }
    }

    private static let schemes: Set<String> = ["http", "https", "ftp", "mailto"]

    nonisolated(unsafe) private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let lock = NSLock()

    /// Every link in `text` (search a line, not a whole file).
    public static func links(in text: String) -> [Link] {
        guard text.contains("://") || text.contains("mailto:") || text.contains("www.") else { return [] }
        let ns = text as NSString
        lock.lock()
        let matches = detector?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []
        lock.unlock()
        return matches.compactMap { match in
            guard let url = match.url, let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else { return nil }
            let written = ns.substring(with: match.range).lowercased()
            guard written.contains("://") || written.hasPrefix("mailto:") || written.hasPrefix("www.") else { return nil }
            return Link(range: match.range, url: url)
        }
    }

    /// The link covering UTF-16 offset `index` of `text`, if any.
    public static func link(in text: String, at index: Int) -> Link? {
        links(in: text).first { NSLocationInRange(index, $0.range) }
    }

    /// The link a whole value is (a CSV cell, a JSON string), or the first
    /// one inside it.
    public static func firstLink(in text: String) -> URL? {
        links(in: text).first?.url
    }
}
