import CryptoKit
import Foundation

/// Finds the icon a project already ships, so the project picker can show
/// it instead of a letter badge. Pure filesystem reads, no subprocess;
/// still a tree walk, so call it off the main thread.
///
/// What counts, best first (each kind loses 10 points per directory level):
/// - `.orchestrator/icon.{svg,png,icns,ico,jpg}`: the user's explicit pick.
/// - Apple apps: the largest image of an `AppIcon.appiconset`, an `.icns`.
/// - Android apps: `ic_launcher-playstore.png`, the densest `mipmap-*/ic_launcher.png`.
/// - Web apps: a root-level `icon.png` / `logo.svg`, a web app manifest's
///   (or browser extension manifest's) largest icon, the `<link rel="icon">`
///   of an `index.html`, then well-known names (`apple-touch-icon`,
///   `icon-512`, `favicon.svg`, `favicon.ico`, `logo.svg`, …) in a web
///   asset folder (`public/`, `app/`, `src/`, `static/`, `assets/`, …).
///
/// Framework placeholders never count: `vite.svg`, `next.svg`, the
/// create-next-app and Nx `favicon.ico`, CRA's `logo192.png`, …
public enum ProjectIconLocator {
    public struct Candidate: Equatable, Sendable {
        public let path: String
        public let score: Int
    }

    /// The best icon under `root`, or nil when the project ships none.
    public static func locate(in root: String) -> String? {
        candidates(in: root).first?.path
    }

    /// Every icon found, best first.
    public static func candidates(in root: String) -> [Candidate] {
        let fm = FileManager.default
        var found: [String: Int] = [:]
        func add(_ path: String, _ score: Int) {
            let path = (path as NSString).standardizingPath
            guard isUsable(path), score > (found[path] ?? .min) else { return }
            found[path] = score
        }

        for ext in ["svg", "png", "icns", "ico", "jpg", "jpeg"] {
            let override = (root as NSString).appendingPathComponent(".orchestrator/icon.\(ext)")
            if fm.fileExists(atPath: override) { add(override, 2000) }
        }

        // Breadth-first so the visit cap keeps the shallow (likelier) part.
        var queue: [(path: String, depth: Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty, visited < maxEntries {
            let (dir, depth) = queue.removeFirst()
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            let dirName = (dir as NSString).lastPathComponent
            for name in names.sorted() {
                visited += 1
                let path = (dir as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
                let relative = String(path.dropFirst(root.count + 1))
                let penalty = depthPenalty(depth: depth + 1, relative: relative)
                if isDir.boolValue {
                    if name.hasSuffix(".appiconset") {
                        if let best = largestAppIconImage(in: path) { add(best, 900 - penalty) }
                    } else if depth + 1 < maxDepth, !isIgnoredDirectory(name) {
                        queue.append((path, depth + 1))
                    }
                    continue
                }
                score(file: name, at: path, in: dir, dirName: dirName, depth: depth, penalty: penalty, add: add)
            }
        }
        return found
            .map { Candidate(path: $0.key, score: $0.value) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.path < $1.path }
    }

    // MARK: - Scoring

    static let maxDepth = 7
    static let maxEntries = 40_000

    private static func score(file name: String, at path: String, in dir: String, dirName: String,
                              depth: Int, penalty: Int, add: (String, Int) -> Void) {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension

        if ext == "icns" {
            add(path, (dirName == "Resources" || depth == 0 ? 880 : 800) - penalty)
            return
        }
        if lower == "ic_launcher-playstore.png" {
            add(path, 880 - penalty)
            return
        }
        if lower == "ic_launcher.png", dirName.hasPrefix("mipmap-") {
            let density: [(String, Int)] = [("xxxhdpi", 50), ("xxhdpi", 40), ("xhdpi", 30), ("hdpi", 20), ("mdpi", 10)]
            let bonus = density.first { dirName.hasSuffix($0.0) }?.1 ?? 0
            add(path, 820 + bonus - penalty)
            return
        }
        if ["manifest.json", "site.webmanifest", "manifest.webmanifest"].contains(lower) {
            if let icon = manifestIcon(path) { add(icon, 700 - penalty) }
            return
        }
        // An app's entry page, not a page an app serves (`public/game/index.html`)
        // or a generated report deep in the tree.
        if lower == "index.html", depth < 3,
           !relativeDirectories(of: path).contains(where: { webStaticDirectories.contains($0) }) {
            if let icon = htmlLinkedIcon(path) { add(icon, 690 - penalty) }
            return
        }
        guard imageExtensions.contains(ext), !placeholderNames.contains(lower) else { return }

        if depth == 0, ["icon.png", "icon.svg", "logo.png", "logo.svg"].contains(lower) {
            add(path, 680)
            return
        }
        guard webAssetDirectories.contains(dirName.lowercased()) else { return }
        let base = (lower as NSString).deletingPathExtension
        let named: Int? = {
            if base.hasPrefix("apple-touch-icon") { return 640 }
            if base.hasPrefix("android-chrome-512") || base == "icon-512" || base == "icon-512x512" { return 635 }
            if base.hasPrefix("android-chrome-192") || base == "icon-192" || base == "icon-192x192" { return 625 }
            if base == "icon" { return 620 }
            if base == "favicon" { return ext == "svg" ? 615 : ext == "png" ? 600 : 550 }
            if base == "logo" { return ext == "svg" ? 560 : 540 }
            return nil
        }()
        if let named { add(path, named - penalty) }
    }

    /// Lowercased directory names on the way to `path` (the last
    /// `maxDepth` levels — enough below any project root).
    private static func relativeDirectories(of path: String) -> [String] {
        path.lowercased().split(separator: "/").dropLast().suffix(maxDepth).map(String.init)
    }

    private static func depthPenalty(depth: Int, relative: String) -> Int {
        let parts = relative.lowercased().split(separator: "/")
        let unlikely = parts.dropLast().contains { incidentalDirectories.contains(String($0)) }
        return depth * 10 + (unlikely ? 300 : 0)
    }

    // MARK: - Formats

    /// The appiconset image with the most pixels (size × scale), from its
    /// `Contents.json`; failing that, its largest image file.
    static func largestAppIconImage(in set: String) -> String? {
        let fm = FileManager.default
        var best: (path: String, pixels: Double)?
        if let data = fm.contents(atPath: (set as NSString).appendingPathComponent("Contents.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let images = json["images"] as? [[String: Any]] {
            for image in images {
                guard let file = image["filename"] as? String else { continue }
                let path = (set as NSString).appendingPathComponent(file)
                guard fm.fileExists(atPath: path) else { continue }
                let side = (image["size"] as? String)?.split(separator: "x").first.flatMap { Double($0) } ?? 0
                let scale = (image["scale"] as? String).flatMap { Double($0.dropLast()) } ?? 1
                let pixels = side * scale
                if pixels > (best?.pixels ?? -1) { best = (path, pixels) }
            }
        }
        if let best { return best.path }
        let files = (try? fm.contentsOfDirectory(atPath: set)) ?? []
        return files
            .filter { imageExtensions.contains(($0.lowercased() as NSString).pathExtension) }
            .map { (set as NSString).appendingPathComponent($0) }
            .max { fileSize($0) < fileSize($1) }
    }

    /// The largest icon a web app manifest (`icons: [{src, sizes}]`) or a
    /// browser extension manifest (`icons: {"128": path}`) declares.
    static func manifestIcon(_ manifest: String) -> String? {
        guard let data = FileManager.default.contents(atPath: manifest),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var entries: [(src: String, size: Int)] = []
        if let list = json["icons"] as? [[String: Any]] {
            for icon in list {
                guard let src = icon["src"] as? String, !src.lowercased().contains("splash") else { continue }
                // Square sizes only: "1240x600" is a splash screen or tile.
                let sizes = ((icon["sizes"] as? String) ?? "").split(separator: " ").map { $0.lowercased().split(separator: "x") }
                let square = sizes.compactMap { $0.count == 2 && $0[0] == $0[1] ? Int($0[0]) : nil }
                guard sizes.isEmpty || !square.isEmpty else { continue }
                entries.append((src, square.max() ?? 0))
            }
        } else if let map = json["icons"] as? [String: String] {
            for (size, src) in map { entries.append((src, Int(size) ?? 0)) }
        }
        let dir = (manifest as NSString).deletingLastPathComponent
        // Windows tiles are padded logos on a plate: the app icon proper
        // (android / ios entries) reads better at badge size.
        func isTile(_ src: String) -> Bool { src.lowercased().contains("windows") || src.lowercased().contains("tile") }
        let ranked = entries.sorted { isTile($0.src) != isTile($1.src) ? !isTile($0.src) : $0.size > $1.size }
        for entry in ranked {
            if let path = resolveWebReference(entry.src, from: dir) { return path }
        }
        return nil
    }

    /// The `href` of an `index.html`'s `<link rel="icon">` (or
    /// `apple-touch-icon`), resolved next to the page or in its `public/`.
    static func htmlLinkedIcon(_ html: String) -> String? {
        guard let data = FileManager.default.contents(atPath: html) else { return nil }
        let text = String(decoding: data.prefix(64 * 1024), as: UTF8.self)
        let dir = (html as NSString).deletingLastPathComponent
        let links = matches(#"<link\b[^>]*>"#, in: text).map { $0[0] }
        // apple-touch-icon is usually the larger, sharper image.
        let ranked = links.sorted { $0.lowercased().contains("apple-touch-icon") && !$1.lowercased().contains("apple-touch-icon") }
        for tag in ranked {
            let lower = tag.lowercased()
            guard lower.contains("rel=\"icon\"") || lower.contains("rel='icon'") || lower.contains("shortcut icon")
                    || lower.contains("apple-touch-icon"),
                  let href = matches(#"href\s*=\s*["']([^"']+)["']"#, in: tag).first?[1],
                  let path = resolveWebReference(href, from: dir) else { continue }
            return path
        }
        return nil
    }

    /// Case-insensitive matches of `pattern`, each as [whole, group 1, …].
    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { i in
                let range = match.range(at: i)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
        }
    }

    /// A page-relative or site-absolute (`/favicon.svg`) reference as a
    /// file: next to the referrer, or in its `public/` / `static/`.
    private static func resolveWebReference(_ ref: String, from dir: String) -> String? {
        guard !ref.hasPrefix("http:"), !ref.hasPrefix("https:"), !ref.hasPrefix("data:") else { return nil }
        let clean = String(ref.split(separator: "?").first ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .replacingOccurrences(of: "%BASE_URL%", with: "")
        guard !clean.isEmpty else { return nil }
        for base in [dir, dir + "/public", dir + "/static", (dir as NSString).deletingLastPathComponent + "/public"] {
            let path = ((base as NSString).appendingPathComponent(clean) as NSString).standardizingPath
            if FileManager.default.fileExists(atPath: path) { return path }
        }
        return nil
    }

    // MARK: - Filters

    static let imageExtensions: Set<String> = ["png", "svg", "ico", "icns", "jpg", "jpeg", "webp"]

    /// Folders whose images are a web app's own assets.
    static let webAssetDirectories: Set<String> = [
        "public", "static", "app", "src", "assets", "web", "www", "images", "img", "icons", "res", "resources",
    ]

    /// Folders a site serves as-is: an `index.html` in them is content, not the app.
    static let webStaticDirectories: Set<String> = ["public", "static", "assets", "www"]

    /// Folders whose images are rarely the project's icon (fixtures, art,
    /// research, previews of the app) — found, but ranked last.
    static let incidentalDirectories: Set<String> = [
        "test", "tests", "e2e", "fixtures", "__fixtures__", "examples", "example", "samples", "docs", "doc",
        "research", "previews", "mockups", "marketing", "art", "coverage", "storybook", "stories", "temp", "tmp",
    ]

    /// Never walked: build output, dependencies, VCS, other checkouts.
    static func isIgnoredDirectory(_ name: String) -> Bool {
        if name.hasPrefix(".") || name.hasSuffix("-worktrees") || name.hasSuffix(".app") { return true }
        return ignoredDirectories.contains(name)
    }

    static let ignoredDirectories: Set<String> = [
        "node_modules", "build", "dist", "out", "Pods", "Carthage", "DerivedData", "vendor", "target",
        "coverage", "test-results", "playwright-report", "bower_components", "venv", "__pycache__",
        "Intermediate", "Binaries", "Saved", "DerivedDataCache",
    ]

    /// Framework scaffolding images, by file name.
    static let placeholderNames: Set<String> = [
        "vite.svg", "next.svg", "vercel.svg", "turborepo.svg", "react.svg", "svelte.svg", "nuxt.svg",
        "logo192.png", "logo512.png", "file.svg", "globe.svg", "window.svg", "astro.svg", "tauri.svg",
        "playwright-logo.svg",
    ]

    /// Framework scaffolding favicons, by MD5: create-next-app, Nx.
    static let placeholderHashes: Set<String> = [
        "c30c7d42707a47a3f4591831641e50dc",
        "d4d62b2ac4cfa63ade7f1766fb098bc5",
    ]

    private static func isUsable(_ path: String) -> Bool {
        guard !placeholderNames.contains((path as NSString).lastPathComponent.lowercased()) else { return false }
        let size = fileSize(path)
        guard size > 0, size < 8 * 1024 * 1024 else { return false }
        guard (path.lowercased() as NSString).pathExtension == "ico", size < 512 * 1024,
              let data = FileManager.default.contents(atPath: path) else { return true }
        let hash = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return !placeholderHashes.contains(hash)
    }

    private static func fileSize(_ path: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0
    }
}
