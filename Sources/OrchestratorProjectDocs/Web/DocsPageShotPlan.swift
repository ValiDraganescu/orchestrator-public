import Foundation

/// Why a docs page could not be shot.
public enum DocsPageShotError: LocalizedError, Equatable {
    case badPath(String)
    case notAPage(String)
    case missing(String)
    case badWidth(Int)
    case badTheme(String)
    case badOutput(String)
    case timedOut(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .badPath(let path):
            return "`path` must be a file inside the docs folder, relative to it (features/<feature>/design/01-screen.html), with no `..` and no hidden part: \(path)"
        case .notAPage(let path):
            return "only .html and .md pages can be shot: \(path)"
        case .missing(let path):
            return "there is no such page in the docs folder: \(path)"
        case .badWidth(let width):
            return "`width` must be \(DocsPageShotPlan.minWidth)…\(DocsPageShotPlan.maxWidth), not \(width)"
        case .badTheme(let theme):
            return "`theme` is `light` or `dark`, not \(theme)"
        case .badOutput(let why):
            return "`output` \(why)"
        case .timedOut(let what):
            return "the page did not finish in \(Int(DocsPageShotPlan.timeout))s (\(what))"
        case .failed(let why):
            return why
        }
    }
}

/// One screenshot of a docs page, checked and ready to render: which file, how wide, which
/// colours, and where the PNG goes. No WebKit here; `DocsPageShooter` renders it.
public struct DocsPageShotPlan: Equatable, Sendable {
    public static let defaultWidth = 1440
    public static let minWidth = 320
    public static let maxWidth = 2560
    /// The tallest picture, in pixels; a longer page is cut there.
    public static let maxHeight = 16000
    /// Load, settle and snapshot together.
    public static let timeout: TimeInterval = 15

    public let projectID: UUID
    public let mainCheckout: URL
    public let docs: URL
    /// Relative to the docs folder.
    public let path: String
    /// The page's file on disk.
    public let file: URL
    /// Its `orc-docs` URL (what an `.html` page is loaded from, and the base of a rendered `.md`).
    public let url: URL
    public let isMarkdown: Bool
    public let width: Int
    /// `light` or `dark`.
    public let theme: String
    public let fullPage: Bool
    public let output: URL

    /// The window height a page of this width is laid out in (what a `100vh` block gets, and
    /// the picture's height when `fullPage` is off).
    public var viewportHeight: Int { width < 700 ? 844 : 900 }

    /// Checks the arguments of `docs_page_shot`. Reads the profile and the disk: call it off main.
    /// - `temporary`: where a page outside `features/<feature>/` is saved by default.
    public static func make(projectID: UUID, mainCheckout: URL, docs: URL, path: String, width: Int? = nil,
                            theme: String? = nil, fullPage: Bool? = nil, output: String? = nil,
                            temporary: URL = FileManager.default.temporaryDirectory) throws -> DocsPageShotPlan {
        guard let parts = DocsPageResolver.components(of: path), !path.hasPrefix("/") else { throw DocsPageShotError.badPath(path) }
        let relative = parts.joined(separator: "/")
        let ext = (relative as NSString).pathExtension.lowercased()
        let isMarkdown = ext == "md" || ext == "markdown"
        guard isMarkdown || ext == "html" || ext == "htm" else { throw DocsPageShotError.notAPage(relative) }

        let width = width ?? defaultWidth
        guard (minWidth...maxWidth).contains(width) else { throw DocsPageShotError.badWidth(width) }
        let theme = (theme ?? "light").lowercased()
        guard theme == "light" || theme == "dark" else { throw DocsPageShotError.badTheme(theme) }

        let roots = DocsPageRoots()
        roots.set(DocsPageRoot(mainCheckout: mainCheckout, docs: docs), for: projectID)
        let url: URL
        let file: URL
        if parts.count >= 3, parts[0] == ArtifactCatalog.folderName, ArtifactCatalog.isValidSlug(parts[1]), !isMarkdown {
            // An artifact's page: loaded through its own server, with `window.orc` and its data.
            guard let artifactURL = ArtifactURL.url(projectID: projectID, slug: parts[1], path: parts.dropFirst(2).joined(separator: "/")) else {
                throw DocsPageShotError.badPath(path)
            }
            guard case .success(let served) = ArtifactScheme.file(for: artifactURL, roots: roots) else { throw DocsPageShotError.missing(relative) }
            (url, file) = (artifactURL, served)
        } else {
            // The page server decides what is a page of the docs: the same allow-list the docs tool windows use.
            let target = parts.reduce(docs) { $0.appendingPathComponent($1) }
            guard DocsPageResolver.isInside(DocsPageResolver.canonical(target), DocsPageResolver.canonical(docs)),
                  let docsURL = DocsPageURL.url(projectID: projectID, mainCheckout: mainCheckout, file: target) else {
                throw DocsPageShotError.badPath(path)
            }
            guard let served = roots.file(for: docsURL) else { throw DocsPageShotError.missing(relative) }
            (url, file) = (docsURL, served)
        }

        let name = "\(((relative as NSString).lastPathComponent as NSString).deletingPathExtension)-\(width)-\(theme).png"
        let destination: URL
        if let output = output?.trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty {
            destination = try checked(output: output, docs: docs, temporary: temporary)
        } else if parts.count >= 3, parts[0] == ArtifactCatalog.folderName, ArtifactCatalog.isValidSlug(parts[1]) {
            destination = docs.appendingPathComponent(ArtifactCatalog.folderName).appendingPathComponent(parts[1])
                .appendingPathComponent(ArtifactCatalog.shotsFolder).appendingPathComponent(name)
        } else if parts.count >= 3, parts[0] == "features", FeatureCatalog.isValidID(parts[1]) {
            destination = docs.appendingPathComponent("features").appendingPathComponent(parts[1])
                .appendingPathComponent("shots").appendingPathComponent(name)
        } else {
            destination = temporary.appendingPathComponent("orc-docs-shots", isDirectory: true)
                .appendingPathComponent(String(projectID.uuidString.prefix(8)).lowercased(), isDirectory: true)
                .appendingPathComponent(name)
        }
        return DocsPageShotPlan(projectID: projectID, mainCheckout: mainCheckout, docs: docs, path: relative, file: file, url: url,
                                isMarkdown: isMarkdown, width: width, theme: theme, fullPage: fullPage ?? true, output: destination)
    }

    /// The folders a picture may be saved under, besides the docs folder: the system's
    /// temporary folders (an agent's scratch folder is in one of them).
    static func temporaryFolders(_ temporary: URL) -> [URL] {
        [temporary, URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true), URL(fileURLWithPath: "/private/tmp", isDirectory: true),
         URL(fileURLWithPath: "/tmp", isDirectory: true)].map(DocsPageResolver.canonical)
    }

    /// An `output` the caller named: absolute, or relative to the docs folder; a `.png` inside
    /// the docs folder or a temporary folder, with no hidden part.
    static func checked(output: String, docs: URL, temporary: URL) throws -> URL {
        guard !output.contains("\\"),
              !output.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw DocsPageShotError.badOutput("has a character a file name can't hold: \(output)")
        }
        let raw = output.hasPrefix("/") ? URL(fileURLWithPath: output) : docs.appendingPathComponent(output)
        guard raw.pathExtension.lowercased() == "png" else { throw DocsPageShotError.badOutput("must end in .png: \(output)") }
        guard !raw.pathComponents.contains("..") else { throw DocsPageShotError.badOutput("must not hold `..`: \(output)") }
        // Symlinks are resolved for the part that exists, so a link can't lead out.
        guard let target = canonicalForWriting(raw) else {
            throw DocsPageShotError.badOutput("goes through a link that leads nowhere: \(output)")
        }
        let home = DocsPageResolver.canonical(docs)
        let allowed = [home] + temporaryFolders(temporary)
        guard let base = allowed.first(where: { DocsPageResolver.isInside(target, $0) }) else {
            throw DocsPageShotError.badOutput("must be inside the docs folder (\(docs.path)) or a temporary folder: \(output)")
        }
        guard !target.pathComponents.dropFirst(base.pathComponents.count).contains(where: { $0.hasPrefix(".") }) else {
            throw DocsPageShotError.badOutput("must not have a hidden part: \(output)")
        }
        return target
    }

    /// The path with the symlinks of its existing folders resolved (the file is not there yet).
    /// Nil when a part of it is a link to something that isn't there: it can't be checked.
    static func canonicalForWriting(_ url: URL) -> URL? {
        var missing: [String] = []
        var folder = url.standardizedFileURL
        while folder.path != "/", !FileManager.default.fileExists(atPath: folder.path) {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path)) != nil { return nil }
            missing.insert(folder.lastPathComponent, at: 0)
            folder = folder.deletingLastPathComponent()
        }
        return missing.reduce(DocsPageResolver.canonical(folder)) { $0.appendingPathComponent($1) }
    }
}

/// A picture that was taken.
public struct DocsPageShot: Equatable, Sendable {
    public let file: URL
    /// Pixels.
    public let width: Int
    public let height: Int
    public let theme: String
    /// The page is taller than `DocsPageShotPlan.maxHeight`; the picture stops there.
    public let cut: Bool
    /// The page's own height, in pixels.
    public let pageHeight: Int
    /// False when fonts or images were still loading when the time ran out.
    public let settled: Bool
}
