import Foundation

/// One tool call of an agent, as the PostToolUse hook reports it.
public struct AgentToolUse: Equatable, Sendable {
    public var project: UUID
    public var session: UUID
    public var toolName: String
    public var filePath: String?    // Read / Edit / Write / MultiEdit / NotebookEdit: the file; Grep / Glob: the folder or file searched
    public var pattern: String?     // Grep / Glob
    public var command: String?     // Bash: the command, at most 1000 characters; relayed only when it contains "knowledge"
    public var cwd: String?         // Bash: the hook's cwd, to resolve relative paths
    public var at: Date

    public init(project: UUID, session: UUID, toolName: String, filePath: String? = nil, pattern: String? = nil,
                command: String? = nil, cwd: String? = nil, at: Date = Date()) {
        self.project = project
        self.session = session
        self.toolName = toolName
        self.filePath = filePath
        self.pattern = pattern
        self.command = command
        self.cwd = cwd
        self.at = at
    }
}

/// Turns an agent's tool call into what it means for the knowledge base.
///
/// Cost: a call whose tool is not a file tool or Bash, whose docs folder is nil, whose path
/// (with `.` and `..` removed as text) does not start with the docs folder's path, or whose
/// Bash command lacks the text `knowledge`, is decided on strings alone. Only a path under
/// the docs folder is resolved on the file system. The docs folder itself is resolved once
/// and cached (`Resolver`). The Bash rules are in `KnowledgeUsageShell.swift`.
public enum KnowledgeUsageClassifier {
    public struct Classified: Equatable, Sendable {
        public var kind: KnowledgeUsageEvent.Kind
        public var source: KnowledgeUsageEvent.Source   // .file or .shell
        public var slug: String?
        public var query: String?

        public init(kind: KnowledgeUsageEvent.Kind, source: KnowledgeUsageEvent.Source, slug: String? = nil, query: String? = nil) {
            self.kind = kind
            self.source = source
            self.slug = slug
            self.query = query
        }
    }

    public enum Outcome: Equatable, Sendable {
        case events([Classified])   // one Bash command can read several documents
        case codeEdit
        case other
    }

    /// `docs`: the project's docs folder, nil when the docs are not set up.
    public static func classify(_ use: AgentToolUse, docs: URL?) -> Outcome {
        Resolver.shared.classify(use, docs: docs)
    }

    private enum Tool {
        case read, write, notebook, search, bash

        init?(_ name: String) {
            switch name {
            case "Read": self = .read
            case "Edit", "Write", "MultiEdit": self = .write
            case "NotebookEdit": self = .notebook
            case "Grep", "Glob": self = .search
            case "Bash": self = .bash
            default: return nil
            }
        }

        var edits: Bool { self == .write || self == .notebook }
    }

    /// A path in the knowledge folder.
    enum KnowledgePath: Equatable {
        /// `knowledge/<slug>.md`, directly in the folder.
        case document(String)
        /// The folder itself or anything else under it (a sub-folder, another file, a glob).
        case folder
    }

    /// The classifier with its cache of resolved docs folders. The app uses `shared`; a test
    /// makes its own with a counting `resolve`.
    final class Resolver: @unchecked Sendable {
        static let shared = Resolver()

        /// A docs folder, as given and as it is on disk.
        struct Folders {
            let given: String       // the path as the app names it, `.` and `..` removed
            let docs: String        // symlinks resolved
            let knowledge: String   // `<docs>/knowledge`, symlinks resolved
        }

        private let resolve: (String) -> String
        private let lock = NSLock()
        private var cache: [String: Folders] = [:]

        /// `resolve`: a path with its symlinks resolved; the one file-system call made here.
        init(resolve: @escaping (String) -> String = Resolver.realPath) {
            self.resolve = resolve
        }

        /// `realpath(3)` of an absolute path; of one that does not exist (a file about to be
        /// written, a deleted one), its nearest existing folder's with the rest appended.
        /// Not `URL.resolvingSymlinksInPath`, which drops `/private` and so gives `/var/…`
        /// and `/private/var/…` different answers from the ones the kernel gives.
        static func realPath(_ path: String) -> String {
            var head = path, tail = ""
            while true {
                if let resolved = realpath(head, nil) {
                    defer { free(resolved) }
                    let real = String(cString: resolved)
                    return tail.isEmpty ? real : (real == "/" ? tail : real + tail)
                }
                guard let slash = head.lastIndex(of: "/"), head.count > 1 else { return path }
                tail = String(head[slash...]) + tail
                head = slash == head.startIndex ? "/" : String(head[..<slash])
            }
        }

        func classify(_ use: AgentToolUse, docs: URL?) -> Outcome {
            guard let tool = Tool(use.toolName) else { return .other }
            if tool == .bash {
                // The one check every Bash command pays.
                guard let docs, let command = use.command, command.contains("knowledge") else { return .other }
                return shell(command, cwd: use.cwd, folders: folders(for: docs))
            }
            // An edit whose path the hook did not relay (an older `orc`, an engine that names
            // its file under a key the relay does not know) could be anywhere, a knowledge
            // document included: it is not counted as a code edit.
            guard let raw = use.filePath, !raw.isEmpty else { return .other }
            let outside: Outcome = tool.edits ? .codeEdit : .other
            guard let docs, raw.hasPrefix("/") else { return outside }
            switch place(raw, in: folders(for: docs)) {
            case .outside:
                return outside
            case .docs:
                return .other
            case .knowledge(let path):
                switch (tool, path) {
                case (.search, _):
                    return .events([Classified(kind: .search, source: .file, query: use.pattern.map(Self.capped))])
                case (.read, .document(let slug)):
                    return .events([Classified(kind: .open, source: .file, slug: slug)])
                case (.write, .document(let slug)):
                    return .events([Classified(kind: .write, source: .file, slug: slug)])
                default:
                    return .other
                }
            }
        }

        static func capped(_ query: String) -> String {
            query.count > KnowledgeUsageEvent.queryLimit ? String(query.prefix(KnowledgeUsageEvent.queryLimit)) : query
        }

        // MARK: Paths

        enum Place: Equatable {
            case outside
            /// Under the docs folder, not in `knowledge/`.
            case docs
            case knowledge(KnowledgePath)
        }

        /// Where an absolute path is. The file system is asked only when the path's text is
        /// under the docs folder (as given, or as resolved).
        func place(_ absolute: String, in folders: Folders) -> Place {
            let path = Self.lexical(absolute)
            guard Self.isUnder(path, folders.given) || Self.isUnder(path, folders.docs) else { return .outside }
            let real = resolve(path)
            guard Self.isUnder(real, folders.docs) else { return .outside }
            guard Self.isUnder(real, folders.knowledge) else { return .docs }
            // A document is a `.md` file directly in the folder; anything deeper is not one.
            let name = real.utf8.count > folders.knowledge.utf8.count ? String(real.dropFirst(folders.knowledge.count + 1)) : ""
            let isDocument = name.count > 3 && name.hasSuffix(".md") && !name.hasPrefix(".")
                && !name.contains(where: { "/*?[".contains($0) })
            return .knowledge(isDocument ? .document(String(name.dropLast(3))) : .folder)
        }

        func folders(for docs: URL) -> Folders {
            let key = docs.path
            lock.lock()
            let cached = cache[key]
            lock.unlock()
            if let cached { return cached }
            // Resolved outside the lock: no lock is held across a file-system call.
            let given = Self.lexical(key)
            let made = Folders(given: given, docs: resolve(given), knowledge: resolve(given + "/knowledge"))
            lock.lock()
            cache[key] = made
            lock.unlock()
            return made
        }

        /// `path` is `folder` or a path inside it.
        static func isUnder(_ path: String, _ folder: String) -> Bool {
            guard path.hasPrefix(folder) else { return false }
            let (p, f) = (path.utf8, folder.utf8)
            return p.count == f.count || folder == "/" || p[p.index(p.startIndex, offsetBy: f.count)] == UInt8(ascii: "/")
        }

        /// An absolute path with empty, `.` and `..` segments removed, as text: no file-system call.
        static func lexical(_ path: String) -> String {
            // The common case: nothing to remove.
            if !path.contains("/.") && !path.contains("//") && !(path.hasSuffix("/") && path.count > 1) { return path }
            var parts: [Substring] = []
            for part in path.split(separator: "/", omittingEmptySubsequences: true) {
                if part == "." { continue }
                if part == ".." { _ = parts.popLast(); continue }
                parts.append(part)
            }
            return "/" + parts.joined(separator: "/")
        }
    }
}
