import Foundation

/// Where a project's pages are served from.
public struct DocsPageRoot: Equatable, Sendable {
    public let mainCheckout: URL
    /// The docs folder (a worktree of `project-docs` inside the main checkout).
    public let docs: URL

    public init(mainCheckout: URL, docs: URL) {
        self.mainCheckout = mainCheckout
        self.docs = docs
    }
}

/// What a request for a path gets.
public enum DocsPageAnswer: Equatable, Sendable {
    /// A file of the app's bundle (`Resources/web/<name>`).
    case bundled(String)
    case file(URL)
    /// The path is not one the page server serves.
    case denied
    /// Allowed, but there is no such file.
    case missing
}

/// Turns the path of an `orc-docs` request into a file, and nothing outside the allow-list:
/// the docs folder, the profile's `serve` folders and its tokens file. No WebKit here.
public enum DocsPageResolver {
    /// The files answered from the bundle when a request's last two components are `app/<name>`.
    public static let bundledAssets: Set<String> = ["page.css", "diagram.js", "tokens.default.css", DocsMermaid.asset]
    public static let defaultTokens = "tokens.default.css"

    /// - `path`: relative to the main checkout, already percent-decoded.
    public static func resolve(path: String, root: DocsPageRoot, profile: DocsProfile) -> DocsPageAnswer {
        guard let parts = components(of: path) else { return .denied }
        let main = canonical(root.mainCheckout)

        if parts.count >= 2, parts[parts.count - 2] == "app" {
            let name = parts[parts.count - 1]
            if bundledAssets.contains(name) { return .bundled(name) }
            if name == "tokens.css" {
                if let tokens = profile.tokensURL(mainCheckout: root.mainCheckout).map(canonical),
                   isInside(tokens, main), isFile(tokens) { return .file(tokens) }
                return .bundled(defaultTokens)
            }
        }

        let target = canonical(parts.reduce(root.mainCheckout) { $0.appendingPathComponent($1) })
        var allowed = [canonical(root.docs)]
        allowed += profile.serveURLs(mainCheckout: root.mainCheckout).map(canonical)
        // A folder the profile names must itself be in the checkout (a symlink could lead out).
        allowed = allowed.filter { $0 == main || isInside($0, main) }
        let tokens = profile.tokensURL(mainCheckout: root.mainCheckout).map(canonical)
        let permitted = allowed.contains { isInside(target, $0) } || (tokens == target && isInside(target, main))
        guard permitted else { return .denied }
        // Symlinks are resolved, so a hidden file can also be reached under another name.
        guard !target.pathComponents.dropFirst(main.pathComponents.count).contains(where: { $0.hasPrefix(".") }) else {
            return .denied
        }
        return isFile(target) ? .file(target) : .missing
    }

    /// The components of a request path; nil when it could leave the checkout or names a
    /// hidden file (`..`, `.git`, a backslash, a control character).
    public static func components(of path: String) -> [String]? {
        guard !path.contains("\\") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return nil }
        for part in parts {
            if part.hasPrefix(".") { return nil }
            if part.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return nil }
        }
        return parts
    }

    /// The `Content-Type` of a file, by extension.
    public static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "json", "map": return "application/json; charset=utf-8"
        case "md", "markdown", "txt": return "text/plain; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "ico": return "image/x-icon"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
    }

    /// A bundled web asset (`Resources/web/<name>`).
    public static func bundledURL(_ name: String) -> URL? {
        guard bundledAssets.contains(name) else { return nil }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        return Bundle.docsResources.url(forResource: base, withExtension: ext, subdirectory: "Resources/web")
            ?? Bundle.docsResources.url(forResource: base, withExtension: ext, subdirectory: "web")
    }

    // MARK: - Paths

    static func canonical(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    static func isInside(_ url: URL, _ folder: URL) -> Bool {
        let base = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        return url.path.hasPrefix(base)
    }

    private static func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }
}
