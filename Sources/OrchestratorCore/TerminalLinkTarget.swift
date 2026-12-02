import AppKit
import Foundation

/// What a clicked terminal link actually points at.
///
/// SwiftTerm hands `requestOpenLink` two kinds of string: an explicit OSC 8
/// link (usually a real URL) and an implicit match from its Ghostty-style
/// detector — `https://…`, but also bare paths such as
/// `src/server/foo.ts:19` or `./lib/x.go`, exactly what Claude Code prints
/// when it cites a file. The library's default handler feeds all of them to
/// `NSWorkspace.open`, which does nothing useful with a relative path.
///
/// `resolve` sorts the string: a URL with a scheme stays a URL; anything
/// else is a path — `~` expanded, an optional `:line` / `:line:col` suffix
/// peeled off, and, when relative, looked up first against the terminal's
/// cwd (where the process that printed it was running) and then against the
/// project root. Pure, so `TerminalLinkTargetTests` covers every shape
/// without touching the disk.
public enum TerminalLinkTarget: Equatable {
    case url(URL)
    /// A regular file. `line` is 1 when the link carried none.
    case file(path: String, line: Int)
    case directory(String)

    /// URL schemes SwiftTerm's implicit detector recognises, plus `file`.
    /// Only these count as URLs — `foo.ts:19` must never be read as scheme
    /// `foo.ts`.
    static let urlSchemes: Set<String> = [
        "http", "https", "mailto", "ftp", "file", "ssh", "git", "tel",
        "magnet", "ipfs", "ipns", "gemini", "gopher", "news",
    ]

    private static let schemeRegex = try! NSRegularExpression(
        pattern: #"^([A-Za-z][A-Za-z0-9+.\-]*):"#)

    /// `path:line` or `path:line:col`, with the line/col digits only.
    private static let lineSuffixRegex = try! NSRegularExpression(
        pattern: #"^(.*?):(\d+)(?::(\d+))?$"#)

    /// `exists` answers (exists, isDirectory) for an absolute path.
    public static func resolve(
        link rawLink: String,
        cwd: String?,
        projectRoot: String?,
        exists: (String) -> (Bool, Bool) = Self.fileSystemExists
    ) -> TerminalLinkTarget? {
        let link = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return nil }

        if let scheme = scheme(of: link), urlSchemes.contains(scheme) {
            if scheme == "file" {
                guard let url = URL(string: link), url.isFileURL else { return nil }
                return resolvePath(url.path, line: 1, cwd: cwd, projectRoot: projectRoot, exists: exists)
            }
            return URL(string: link).map { .url($0) }
        }

        let (path, line) = splitLineSuffix(link)
        return resolvePath(path, line: line, cwd: cwd, projectRoot: projectRoot, exists: exists)
    }

    // MARK: - Pieces

    static func scheme(of link: String) -> String? {
        let range = NSRange(link.startIndex..., in: link)
        guard let match = schemeRegex.firstMatch(in: link, range: range),
              let schemeRange = Range(match.range(at: 1), in: link)
        else { return nil }
        return link[schemeRange].lowercased()
    }

    /// Peels `:line` / `:line:col` off the end. Returns the path and the line
    /// (1 when absent).
    static func splitLineSuffix(_ link: String) -> (String, Int) {
        let range = NSRange(link.startIndex..., in: link)
        guard let match = lineSuffixRegex.firstMatch(in: link, range: range),
              let pathRange = Range(match.range(at: 1), in: link),
              let lineRange = Range(match.range(at: 2), in: link),
              let line = Int(link[lineRange]), line > 0
        else { return (link, 1) }
        let path = String(link[pathRange])
        return path.isEmpty ? (link, 1) : (path, line)
    }

    /// Candidate absolute paths in lookup order. An absolute or `~` path is
    /// its own only candidate; a relative one is tried under the cwd, then
    /// under the project root.
    static func candidates(for path: String, cwd: String?, projectRoot: String?) -> [String] {
        if path.hasPrefix("/") { return [path] }
        if path.hasPrefix("~") { return [(path as NSString).expandingTildeInPath] }
        var out: [String] = []
        for base in [cwd, projectRoot].compactMap({ $0 }) where !base.isEmpty {
            let joined = (base as NSString).appendingPathComponent(path)
            let standardized = (joined as NSString).standardizingPath
            if !out.contains(standardized) { out.append(standardized) }
        }
        return out
    }

    private static func resolvePath(
        _ path: String,
        line: Int,
        cwd: String?,
        projectRoot: String?,
        exists: (String) -> (Bool, Bool)
    ) -> TerminalLinkTarget? {
        for candidate in candidates(for: path, cwd: cwd, projectRoot: projectRoot) {
            let (present, isDirectory) = exists(candidate)
            guard present else { continue }
            return isDirectory ? .directory(candidate) : .file(path: candidate, line: line)
        }
        return nil
    }

    public static func fileSystemExists(_ path: String) -> (Bool, Bool) {
        var isDir: ObjCBool = false
        let present = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        return (present, isDir.boolValue)
    }
}

/// Opens a terminal link the way the operator expects: files in the app's
/// own file viewer, selected in the project's file tree (`openFile`, set
/// by the app through `TerminalStore.fileLinkHandler`), directories in
/// Finder, URLs in the default browser. Without an `openFile` (no window to
/// show it in) a file opens in its default app.
///
/// Never called from a view body: it runs from the click handler.
public enum TerminalLinkOpener {
    @MainActor
    public static func open(link: String, cwd: String?, projectRoot: String?, openFile: ((_ path: String, _ line: Int) -> Bool)? = nil) {
        guard let target = TerminalLinkTarget.resolve(link: link, cwd: cwd, projectRoot: projectRoot) else {
            Log.info("terminal link not resolvable: \(link)")
            NSSound.beep()
            return
        }
        switch target {
        case .url(let url):
            NSWorkspace.shared.open(url)
        case .directory(let path):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .file(let path, let line):
            if openFile?(path, line) == true { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
    }
}
