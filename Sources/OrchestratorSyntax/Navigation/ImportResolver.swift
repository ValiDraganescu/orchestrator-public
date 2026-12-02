import Foundation

/// Turns what an import or a string names into a file on disk, the way the
/// language's tooling would find it:
///
/// - JS / TS: relative paths with the extensions and `index` files Node and
///   TypeScript try (`./a.js` also finds `a.ts`), `tsconfig.json` /
///   `jsconfig.json` `baseUrl` and `paths` (with `extends`), then
///   `node_modules` up the tree (`types`, `typings`, `module`, `main`, index).
/// - Python: relative (`.models`) and absolute (`app.models`) modules, as
///   `x.py` or `x/__init__.py`, from the root, `src/`, or any folder holding
///   that path.
/// - Go: an import path under the `go.mod` module → that package's folder
///   (its first non-test `.go` file).
/// - Rust: `mod foo;` → `foo.rs` / `foo/mod.rs`.
/// - CSS / SCSS `@import`: with Sass partials (`_name.scss`).
/// - Anything else (a path in a string, a comment, Markdown): relative to
///   the file, to the root, or the one indexed file whose path ends with it.
///
/// Everything is an absolute path; `files` are the checkout's paths
/// relative to `root` (the Search Everywhere index).
struct ImportResolver: Sendable {
    let root: String
    let files: [String]

    private static let scriptExtensions = ["ts", "tsx", "d.ts", "js", "jsx", "mjs", "cjs", "mts", "cts", "json", "vue", "svelte"]

    /// The file an import specifier names, from `fromFile`.
    func resolveImport(_ spec: String, from fromFile: String, language: SyntaxLanguage) -> String? {
        let dir = (fromFile as NSString).deletingLastPathComponent
        switch language {
        case .javascript, .typescript, .tsx:
            if spec.hasPrefix(".") || spec.hasPrefix("/") {
                return resolveScript((spec.hasPrefix("/") ? spec : (dir as NSString).appendingPathComponent(spec)))
            }
            return resolveTSConfigPath(spec, from: dir) ?? resolveNodeModule(spec, from: dir)
        case .python:
            return resolvePythonModule(spec, from: dir)
        case .go:
            return resolveGoPackage(spec, from: dir)
        case .rust:
            return resolveRustModule(spec, from: fromFile)
        case .css:
            return resolveStyle(spec, from: dir)
        default:
            return resolvePath(spec, from: fromFile)
        }
    }

    /// A path written anywhere: relative to the file, the root, or the one
    /// indexed file whose relative path ends with it.
    func resolvePath(_ raw: String, from fromFile: String) -> String? {
        var path = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t'\"`()<>[]{},;"))
        if let hash = path.firstIndex(of: "#") { path = String(path[..<hash]) }
        if let query = path.firstIndex(of: "?") { path = String(path[..<query]) }
        // `file.ts:42` / `file.ts:42:7`: drop the position.
        while let colon = path.lastIndex(of: ":"), path[path.index(after: colon)...].allSatisfy(\.isNumber), colon != path.startIndex {
            path = String(path[..<colon])
        }
        guard !path.isEmpty, path.count < 400 else { return nil }
        if path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst(1) }
        let dir = (fromFile as NSString).deletingLastPathComponent
        let candidates = path.hasPrefix("/")
            ? [path, (root as NSString).appendingPathComponent(path)]
            : [(dir as NSString).appendingPathComponent(path), (root as NSString).appendingPathComponent(path)]
        for candidate in candidates {
            let standard = (candidate as NSString).standardizingPath
            if isFile(standard) { return standard }
        }
        // A bare name or partial path: the single indexed file ending with it.
        let tail = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        guard tail.contains(".") || tail.contains("/"), !tail.hasPrefix("../") else { return nil }
        let hits = files.filter { $0 == tail || $0.hasSuffix("/" + tail) }
        guard let best = hits.min(by: { $0.count < $1.count }), hits.count == 1 || hits.filter({ $0.count == best.count }).count == 1 else {
            return nil
        }
        return (root as NSString).appendingPathComponent(best)
    }

    // MARK: JS / TS

    private func resolveScript(_ base: String) -> String? {
        let base = (base as NSString).standardizingPath
        if isFile(base) { return base }
        for ext in Self.scriptExtensions where isFile(base + "." + ext) { return base + "." + ext }
        // ESM-style `./a.js` written for a `.ts` source.
        let ext = (base as NSString).pathExtension
        if ["js", "jsx", "mjs", "cjs"].contains(ext) {
            let stem = (base as NSString).deletingPathExtension
            for alt in ["ts", "tsx", "mts", "cts", "d.ts"] where isFile(stem + "." + alt) { return stem + "." + alt }
        }
        if isDirectory(base) {
            if let main = packageEntry(base) { return main }
            for ext in Self.scriptExtensions where isFile(base + "/index." + ext) { return base + "/index." + ext }
        }
        return nil
    }

    /// `baseUrl` + `paths` from the nearest tsconfig / jsconfig.
    private func resolveTSConfigPath(_ spec: String, from dir: String) -> String? {
        guard let config = nearestTSConfig(from: dir) else { return nil }
        let base = config.baseUrl ?? config.dir
        for (pattern, targets) in config.paths.sorted(by: { $0.key.count > $1.key.count }) {
            let captured: String?
            if pattern.hasSuffix("*") {
                let prefix = String(pattern.dropLast())
                captured = spec.hasPrefix(prefix) ? String(spec.dropFirst(prefix.count)) : nil
            } else {
                captured = spec == pattern ? "" : nil
            }
            guard let captured else { continue }
            for target in targets {
                let substituted = target.replacingOccurrences(of: "*", with: captured)
                if let hit = resolveScript((base as NSString).appendingPathComponent(substituted)) { return hit }
            }
        }
        if config.baseUrl != nil, let hit = resolveScript((base as NSString).appendingPathComponent(spec)) { return hit }
        return nil
    }

    private struct TSConfig {
        var dir: String
        var baseUrl: String?
        var paths: [String: [String]] = [:]
    }

    private func nearestTSConfig(from dir: String) -> TSConfig? {
        var current = dir
        while current.hasPrefix(root) || current == root {
            for name in ["tsconfig.json", "jsconfig.json"] {
                let path = (current as NSString).appendingPathComponent(name)
                if isFile(path), let config = loadTSConfig(path, depth: 0) { return config }
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { break }
            current = parent
        }
        return nil
    }

    private func loadTSConfig(_ path: String, depth: Int) -> TSConfig? {
        guard depth < 4, let json = Self.readJSONC(path) else { return nil }
        let dir = (path as NSString).deletingLastPathComponent
        var config = TSConfig(dir: dir)
        // `extends` first, then this file's own options over it.
        if let parent = json["extends"] as? String {
            let parentPath = parent.hasPrefix(".") ? (dir as NSString).appendingPathComponent(parent) : parent
            let withExt = parentPath.hasSuffix(".json") ? parentPath : parentPath + ".json"
            if let inherited = loadTSConfig((withExt as NSString).standardizingPath, depth: depth + 1) { config = inherited }
        }
        let options = json["compilerOptions"] as? [String: Any] ?? [:]
        if let baseUrl = options["baseUrl"] as? String {
            config.baseUrl = ((dir as NSString).appendingPathComponent(baseUrl) as NSString).standardizingPath
        }
        if let paths = options["paths"] as? [String: [String]] {
            config.paths = paths
            // `paths` without `baseUrl` resolve from the config's folder.
            if options["baseUrl"] == nil { config.baseUrl = config.baseUrl ?? dir }
        }
        return config
    }

    /// JSON with comments and trailing commas (tsconfig's dialect).
    static func readJSONC(_ path: String) -> [String: Any]? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var out = ""
        var inString = false, escaped = false
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            let next = text.index(after: i) < text.endIndex ? text[text.index(after: i)] : nil
            if inString {
                out.append(c)
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
                out.append(c)
            } else if c == "/", next == "/" {
                while i < text.endIndex, text[i] != "\n" { i = text.index(after: i) }
                continue
            } else if c == "/", next == "*" {
                i = text.index(i, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                while i < text.endIndex, !(text[i] == "*" && text.index(after: i) < text.endIndex && text[text.index(after: i)] == "/") {
                    i = text.index(after: i)
                }
                i = text.index(i, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                continue
            } else {
                out.append(c)
            }
            i = text.index(after: i)
        }
        let noTrailingCommas = out.replacingOccurrences(of: #",(\s*[}\]])"#, with: "$1", options: .regularExpression)
        return (try? JSONSerialization.jsonObject(with: Data(noTrailingCommas.utf8))) as? [String: Any]
    }

    private func resolveNodeModule(_ spec: String, from dir: String) -> String? {
        let parts = spec.split(separator: "/").map(String.init)
        guard let first = parts.first else { return nil }
        let packageName = first.hasPrefix("@") && parts.count > 1 ? first + "/" + parts[1] : first
        let subpath = spec.dropFirst(packageName.count).drop { $0 == "/" }
        var current = dir
        while true {
            let packageDir = ((current as NSString).appendingPathComponent("node_modules") as NSString).appendingPathComponent(packageName)
            if isDirectory(packageDir) {
                if !subpath.isEmpty { return resolveScript((packageDir as NSString).appendingPathComponent(String(subpath))) }
                // `@types/<name>` beats the package's compiled JS.
                return packageEntry(packageDir) ?? resolveScript(packageDir + "/index")
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { break }
            current = parent
        }
        return nil
    }

    private func packageEntry(_ packageDir: String) -> String? {
        guard let json = Self.readJSONC(packageDir + "/package.json") else { return nil }
        for key in ["types", "typings", "module", "main"] {
            if let entry = json[key] as? String, let hit = resolveScript((packageDir as NSString).appendingPathComponent(entry)) {
                return hit
            }
        }
        return nil
    }

    // MARK: Python

    private func resolvePythonModule(_ spec: String, from dir: String) -> String? {
        let dots = spec.prefix { $0 == "." }.count
        let rest = spec.dropFirst(dots).split(separator: ".").map(String.init)
        if dots > 0 {
            var base = dir
            for _ in 1..<dots { base = (base as NSString).deletingLastPathComponent }
            return pythonModule(in: base, parts: rest)
        }
        for base in [root, (root as NSString).appendingPathComponent("src"), dir] {
            if let hit = pythonModule(in: base, parts: rest) { return hit }
        }
        // A source root somewhere below: the shortest indexed path ending with it.
        let path = rest.joined(separator: "/")
        let hit = files
            .filter { $0.hasSuffix("/" + path + ".py") || $0 == path + ".py" || $0.hasSuffix("/" + path + "/__init__.py") || $0 == path + "/__init__.py" }
            .min { $0.count < $1.count }
        return hit.map { (root as NSString).appendingPathComponent($0) }
    }

    private func pythonModule(in base: String, parts: [String]) -> String? {
        let path = parts.isEmpty ? base : (base as NSString).appendingPathComponent(parts.joined(separator: "/"))
        if isFile(path + ".py") { return path + ".py" }
        if isFile(path + ".pyi") { return path + ".pyi" }
        if isFile(path + "/__init__.py") { return path + "/__init__.py" }
        return nil
    }

    // MARK: Go

    private func resolveGoPackage(_ spec: String, from dir: String) -> String? {
        var current = dir
        while current.hasPrefix(root) {
            let mod = (current as NSString).appendingPathComponent("go.mod")
            if let text = try? String(contentsOfFile: mod, encoding: .utf8),
               let line = text.split(separator: "\n").first(where: { $0.hasPrefix("module ") }) {
                let module = line.dropFirst("module ".count).trimmingCharacters(in: .whitespaces)
                guard spec == module || spec.hasPrefix(module + "/") else { return nil }
                let packageDir = (current as NSString).appendingPathComponent(String(spec.dropFirst(module.count)))
                return firstGoFile(in: packageDir)
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { break }
            current = parent
        }
        return nil
    }

    private func firstGoFile(in dir: String) -> String? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        let base = (dir as NSString).lastPathComponent
        let sources = names.filter { $0.hasSuffix(".go") && !$0.hasSuffix("_test.go") }.sorted()
        let pick = sources.first { $0 == base + ".go" } ?? sources.first
        return pick.map { (dir as NSString).appendingPathComponent($0) }
    }

    // MARK: Rust

    private func resolveRustModule(_ name: String, from file: String) -> String? {
        let dir = (file as NSString).deletingLastPathComponent
        let stem = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        // `mod.rs`, `lib.rs`, `main.rs` own their folder; `foo.rs` owns `foo/`.
        let owner = ["mod", "lib", "main"].contains(stem) ? dir : (dir as NSString).appendingPathComponent(stem)
        for candidate in [owner + "/" + name + ".rs", owner + "/" + name + "/mod.rs"] where isFile(candidate) {
            return candidate
        }
        return nil
    }

    // MARK: CSS

    private func resolveStyle(_ spec: String, from dir: String) -> String? {
        let base = ((dir as NSString).appendingPathComponent(spec) as NSString).standardizingPath
        let folder = (base as NSString).deletingLastPathComponent
        let name = (base as NSString).lastPathComponent
        var candidates = [base]
        for ext in ["css", "scss", "sass", "less"] {
            candidates.append(base + "." + ext)
            candidates.append(folder + "/_" + name + "." + ext)
        }
        candidates.append(folder + "/_" + name)
        return candidates.first(where: isFile) ?? resolvePath(spec, from: dir + "/x")
    }

    // MARK: Disk

    private func isFile(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
