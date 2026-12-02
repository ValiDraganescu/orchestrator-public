import Foundation

/// Which features' docs mention a page's path. A port of the supervisor web app's rule
/// (`project-tree.mjs`):
///
///     new RegExp(`(^|[^\\w/.-])${escaped path}(?=$|[^\\w/-])`).test(text)
///
/// over each feature's `.md` and `.html` files joined by newlines: the path counts when it
/// stands with a non-path character on each side. So `/sites` is mentioned by "open `/sites`."
/// and by `href="/sites"`, but not by `/sites/new`, `/sites-old`, `app/sites` or `x.com/sites`.
/// The entry point's own page (`/`) is never matched.
public struct ProjectTreeMentions: Sendable {
    struct FeatureText: Sendable {
        let feature: ProjectTreeFeature
        let text: [UInt8]
    }

    let texts: [FeatureText]

    /// Features in the order given (the list's: newest first), each with its docs' text.
    public init(features: [(feature: ProjectTreeFeature, text: String)]) {
        texts = features.map { FeatureText(feature: $0.feature, text: Array($0.text.utf8)) }
    }

    /// Reads `<docs>/features/*`: every `.md` and `.html` of each feature folder, at any depth,
    /// hidden files and folders aside. File reads: call it off the main actor.
    public static func load(docs: URL) -> ProjectTreeMentions {
        ProjectTreeMentions(features: FeatureCatalog(docs: docs).list().map { feature in
            (ProjectTreeFeature(id: feature.id, title: feature.title),
             files(in: feature.folder).map(read).joined(separator: "\n"))
        })
    }

    /// The features whose docs mention the path, in list order.
    public func features(mentioning path: String) -> [ProjectTreeFeature] {
        guard !path.isEmpty, path != "/" else { return [] }
        let needle = Array(path.utf8)
        return texts.filter { Self.mentions(needle, in: $0.text) }.map(\.feature)
    }

    /// Whether `text` mentions `path` by the rule above.
    public static func mentions(_ path: String, in text: String) -> Bool {
        guard !path.isEmpty, path != "/" else { return false }
        return mentions(Array(path.utf8), in: Array(text.utf8))
    }

    // MARK: The rule

    // JavaScript's `\w` is ASCII only, so every byte of a non-ASCII character is "not a path
    // character", exactly as the UTF-16 unit it stands for is in the web app.
    private static func isWord(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F
    }

    /// `[\w/.-]`: what may not stand before the path.
    private static func blocksBefore(_ byte: UInt8) -> Bool { isWord(byte) || byte == 0x2F || byte == 0x2E || byte == 0x2D }
    /// `[\w/-]`: what may not stand after it (a full stop may: "open /sites.").
    private static func blocksAfter(_ byte: UInt8) -> Bool { isWord(byte) || byte == 0x2F || byte == 0x2D }

    private static func mentions(_ needle: [UInt8], in text: [UInt8]) -> Bool {
        guard !needle.isEmpty, text.count >= needle.count else { return false }
        return text.withUnsafeBufferPointer { hay in
            needle.withUnsafeBufferPointer { pin in
                guard let start = hay.baseAddress, let pattern = pin.baseAddress else { return false }
                var offset = 0
                while offset + pin.count <= hay.count {
                    guard let found = memmem(start + offset, hay.count - offset, pattern, pin.count) else { return false }
                    let at = start.distance(to: found.assumingMemoryBound(to: UInt8.self))
                    let end = at + pin.count
                    if (at == 0 || !blocksBefore(hay[at - 1])) && (end == hay.count || !blocksAfter(hay[end])) { return true }
                    offset = at + 1
                }
                return false
            }
        }
    }

    // MARK: Files

    /// The `.md` and `.html` files of a feature folder, as the web app walked it: names that
    /// start with a dot are skipped at every level, and a link to a folder is not followed.
    static func files(in folder: URL) -> [URL] {
        var out: [URL] = []
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = entry.lastPathComponent
            if name.hasPrefix(".") { continue }
            if (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                out.append(contentsOf: files(in: entry))
            } else if name.hasSuffix(".md") || name.hasSuffix(".html") {
                out.append(entry)
            }
        }
        return out
    }

    private static func read(_ file: URL) -> String {
        (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
