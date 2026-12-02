import Foundation
import OrchestratorShared

/// A language offered by New Scratch File (⌥⌘N): its name and the
/// extension the scratch gets.
public struct ScratchLanguage: Hashable, Sendable, Identifiable {
    public let name: String
    /// Without the dot.
    public let ext: String

    public var id: String { ext }

    public init(name: String, ext: String) {
        self.name = name
        self.ext = ext
    }

    /// JetBrains' list, give or take: what the file viewer highlights plus
    /// the usual data formats. Alphabetical; Plain Text is first.
    public static let catalogue: [ScratchLanguage] = [
        .init(name: "Plain Text", ext: "txt"),
        .init(name: "C", ext: "c"),
        .init(name: "C#", ext: "cs"),
        .init(name: "C++", ext: "cpp"),
        .init(name: "CSS", ext: "css"),
        .init(name: "CSV", ext: "csv"),
        .init(name: "Dart", ext: "dart"),
        .init(name: "Diff", ext: "diff"),
        .init(name: "Dockerfile", ext: "dockerfile"),
        .init(name: "Elixir", ext: "ex"),
        .init(name: "Go", ext: "go"),
        .init(name: "GraphQL", ext: "graphql"),
        .init(name: "Haskell", ext: "hs"),
        .init(name: "HTML", ext: "html"),
        .init(name: "HTTP Request", ext: "http"),
        .init(name: "INI", ext: "ini"),
        .init(name: "Java", ext: "java"),
        .init(name: "JavaScript", ext: "js"),
        .init(name: "JSON", ext: "json"),
        .init(name: "JSX", ext: "jsx"),
        .init(name: "Kotlin", ext: "kt"),
        .init(name: "Kotlin Script", ext: "kts"),
        .init(name: "Log", ext: "log"),
        .init(name: "Lua", ext: "lua"),
        .init(name: "Makefile", ext: "mk"),
        .init(name: "Markdown", ext: "md"),
        .init(name: "Nix", ext: "nix"),
        .init(name: "Objective-C", ext: "m"),
        .init(name: "PHP", ext: "php"),
        .init(name: "Properties", ext: "properties"),
        .init(name: "Protocol Buffers", ext: "proto"),
        .init(name: "Python", ext: "py"),
        .init(name: "R", ext: "r"),
        .init(name: "Ruby", ext: "rb"),
        .init(name: "Rust", ext: "rs"),
        .init(name: "Scala", ext: "scala"),
        .init(name: "SCSS", ext: "scss"),
        .init(name: "Shell Script", ext: "sh"),
        .init(name: "SQL", ext: "sql"),
        .init(name: "SVG", ext: "svg"),
        .init(name: "Svelte", ext: "svelte"),
        .init(name: "Swift", ext: "swift"),
        .init(name: "Terraform", ext: "tf"),
        .init(name: "TOML", ext: "toml"),
        .init(name: "TSX", ext: "tsx"),
        .init(name: "TypeScript", ext: "ts"),
        .init(name: "Vue", ext: "vue"),
        .init(name: "XML", ext: "xml"),
        .init(name: "YAML", ext: "yaml"),
        .init(name: "Zsh", ext: "zsh"),
    ]

    /// The extension typed in the filter (`toml`, `.toml`), or nil when it
    /// can't be one: letters, digits, `_`, `-`, `+`, up to 16.
    public static func typedExtension(_ query: String) -> String? {
        var text = query.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix(".") { text.removeFirst() }
        guard !text.isEmpty, text.count <= 16 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_-+")
        guard text.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return text
    }

    /// The languages matching `query`, best first: name or extension equal,
    /// then a prefix of either, then contained in the name. An empty query
    /// lists `recent` (extensions, most recent first) and then the
    /// catalogue. A typed extension the catalogue lacks comes last as its
    /// own language, so any extension can be made.
    public static func matching(_ query: String, recent: [String] = [], in languages: [ScratchLanguage] = catalogue) -> [ScratchLanguage] {
        var q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.hasPrefix(".") { q.removeFirst() }
        if q.isEmpty {
            let recents = recent.compactMap { ext in languages.first { $0.ext == ext } ?? custom(ext) }
            return recents + languages.filter { lang in !recents.contains { $0.ext == lang.ext } }
        }
        func tier(_ lang: ScratchLanguage) -> Int? {
            let name = lang.name.lowercased()
            if lang.ext == q || name == q { return 0 }
            if lang.ext.hasPrefix(q) || name.hasPrefix(q) { return 1 }
            if name.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return 2 }
            if name.contains(q) { return 3 }
            return nil
        }
        var out = languages.compactMap { lang in tier(lang).map { (lang, $0) } }
            .enumerated()
            .sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }
            .map(\.element.0)
        if let ext = typedExtension(query), !out.contains(where: { $0.ext == ext }) {
            out.append(custom(ext))
        }
        return out
    }

    static func custom(_ ext: String) -> ScratchLanguage {
        ScratchLanguage(name: ".\(ext) file", ext: ext)
    }
}

/// The scratch files: global, like JetBrains' Scratches, in
/// `<App Support>/scratches/`. Named `scratch.<ext>`, then `scratch_1`,
/// `scratch_2`… per extension. Nothing here ever deletes one.
public struct ScratchStore: Sendable {
    public let directory: String

    public init(directory: String = ScratchStore.defaultDirectory()) {
        self.directory = directory
    }

    public static func defaultDirectory() -> String {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base
            .appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("scratches", isDirectory: true)
            .path
    }

    /// Makes a new, empty scratch with this extension and returns its path.
    public func create(ext: String) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
        var index = 0
        while true {
            let name = index == 0 ? "scratch.\(ext)" : "scratch_\(index).\(ext)"
            let path = (directory as NSString).appendingPathComponent(name)
            // `createFile` would overwrite; an exclusive open never does.
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if fd >= 0 {
                close(fd)
                return path
            }
            guard errno == EEXIST else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path, NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)])
            }
            index += 1
        }
    }

    /// Every scratch, most recently modified first.
    public func list() -> [Scratch] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
        return names.compactMap { name -> Scratch? in
            guard !name.hasPrefix(".") else { return nil }
            let path = (directory as NSString).appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: path), attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
            return Scratch(path: path, modified: attrs[.modificationDate] as? Date ?? .distantPast)
        }
        .sorted { ($0.modified, $1.name) > ($1.modified, $0.name) }
    }

    public struct Scratch: Hashable, Sendable, Identifiable {
        public let path: String
        public let modified: Date
        public var id: String { path }
        public var name: String { (path as NSString).lastPathComponent }
    }
}

/// The extensions picked in New Scratch File, most recent first, so the
/// last few sit at the top of the list (`UserDefaults`).
public enum ScratchRecents {
    static let key = "scratchRecentExtensions"
    static let limit = 5

    public static func load(_ defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    public static func note(_ ext: String, _ defaults: UserDefaults = .standard) {
        var list = load(defaults).filter { $0 != ext }
        list.insert(ext, at: 0)
        defaults.set(Array(list.prefix(limit)), forKey: key)
    }
}
