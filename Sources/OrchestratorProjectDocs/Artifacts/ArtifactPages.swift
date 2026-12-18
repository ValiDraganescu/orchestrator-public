import Foundation

/// A page of an artifact the viewer's address bar offers: an address inside the artifact
/// (`/reports/q3.html`, `/#/orders`) and its title.
public struct ArtifactPageEntry: Equatable, Hashable, Sendable {
    public let address: String
    public let title: String

    public init(address: String, title: String) {
        self.address = address
        self.title = title
    }
}

/// The pages of an artifact, for the address bar's suggestions:
///
/// - the routes its `artifact.json` names in `pages` (an app that routes itself, `#/orders` or
///   `/orders`): `"pages": [{ "path": "#/orders", "title": "Orders" }, "reports/q3.html"]`, first,
///   in their order;
/// - then every `.html` file of its folder (not `shots/` or `migrations/`, nothing hidden), with
///   its `<title>`; `index.html` is `/`.
///
/// Reads the disk: off main.
public enum ArtifactPages {
    static let limit = 500

    public static func list(in dir: URL) -> [ArtifactPageEntry] {
        var seen = Set<String>()
        var pages: [ArtifactPageEntry] = []
        func add(_ entry: ArtifactPageEntry) {
            guard pages.count < limit, seen.insert(entry.address).inserted else { return }
            pages.append(entry)
        }
        declared(in: dir).forEach(add)
        files(in: dir).forEach(add)
        return pages
    }

    /// `artifact.json`'s `pages`.
    static func declared(in dir: URL) -> [ArtifactPageEntry] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(ArtifactCatalog.manifestFile)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pages = object["pages"] as? [Any] else { return [] }
        return pages.compactMap { item -> ArtifactPageEntry? in
            let path: String?, title: String?
            if let text = item as? String {
                path = text
                title = nil
            } else if let entry = item as? [String: Any] {
                path = (entry["path"] ?? entry["address"] ?? entry["route"]) as? String
                title = entry["title"] as? String
            } else {
                return nil
            }
            guard let address = path.map(normalized), !address.isEmpty else { return nil }
            return ArtifactPageEntry(address: address, title: title ?? address)
        }
    }

    /// Every `.html` file, by path.
    static func files(in dir: URL) -> [ArtifactPageEntry] {
        let skipped: Set<String> = [ArtifactCatalog.shotsFolder, ArtifactCatalog.migrationsFolder, "node_modules"]
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles]) else { return [] }
        var found: [(String, URL)] = []
        for case let url as URL in walker {
            let relative = String(url.path.dropFirst(dir.path.count + 1))
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                if skipped.contains(relative) { walker.skipDescendants() }
                continue
            }
            guard ["html", "htm"].contains(url.pathExtension.lowercased()) else { continue }
            found.append((relative, url))
            if found.count >= limit { break }
        }
        return found.sorted { lhs, rhs in
            // The page first, then by path.
            if lhs.0 == ArtifactCatalog.pageFile { return true }
            if rhs.0 == ArtifactCatalog.pageFile { return false }
            return lhs.0.localizedStandardCompare(rhs.0) == .orderedAscending
        }
        .map { relative, url in
            let address = relative == ArtifactCatalog.pageFile ? "/" : "/" + relative
            return ArtifactPageEntry(address: address, title: title(of: url) ?? relative)
        }
    }

    /// A route as the address bar shows it: from `/`, a fragment on the page (`#/orders` → `/#/orders`).
    static func normalized(_ path: String) -> String {
        let text = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "" }
        if text.hasPrefix("#") || text.hasPrefix("?") { return "/" + text }
        return text.hasPrefix("/") ? text : "/" + text
    }

    /// The `<title>` in the first 16 KB of a page.
    static func title(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 16_384) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard let open = text.range(of: "<title", options: .caseInsensitive),
              let start = text.range(of: ">", range: open.upperBound..<text.endIndex),
              let end = text.range(of: "</title", options: .caseInsensitive, range: start.upperBound..<text.endIndex) else { return nil }
        let title = text[start.upperBound..<end.lowerBound]
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? nil : title
    }

    /// The pages whose address or title holds every word of `query` (case and accents ignored),
    /// best first: a title or address starting with the query, then a word starting with it, then
    /// the rest, each in the list's order.
    public static func matching(_ query: String, in pages: [ArtifactPageEntry]) -> [ArtifactPageEntry] {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return pages }
        let words = needle.split(whereSeparator: \.isWhitespace).map(String.init)
        func rank(_ page: ArtifactPageEntry) -> Int? {
            let haystack = page.title + " " + page.address
            guard words.allSatisfy({ haystack.range(of: $0, options: options) != nil }) else { return nil }
            let bareAddress = page.address.hasPrefix("/") ? String(page.address.dropFirst()) : page.address
            let bareNeedle = needle.hasPrefix("/") ? String(needle.dropFirst()) : needle
            if page.title.range(of: needle, options: options.union(.anchored)) != nil
                || bareAddress.range(of: bareNeedle, options: options.union(.anchored)) != nil { return 0 }
            let wordStarts = haystack.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            if wordStarts.contains(where: { $0.range(of: words[0], options: options.union(.anchored)) != nil }) { return 1 }
            return 2
        }
        return pages.enumerated()
            .compactMap { index, page in rank(page).map { (rank: $0, index: index, page: page) } }
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.index < $1.index }
            .map(\.page)
    }
}
