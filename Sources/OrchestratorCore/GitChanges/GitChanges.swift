import Foundation

/// One file git reports as pending in a checkout, in one group. A file
/// both staged and changed again since shows twice: once per group.
public struct GitChange: Equatable, Hashable, Sendable, Identifiable {
    public enum Group: String, CaseIterable, Sendable {
        case conflicts, staged, unstaged, untracked

        public var title: String {
            switch self {
            case .conflicts: return "Conflicts"
            case .staged: return "Staged"
            case .unstaged: return "Changes"
            case .untracked: return "Untracked"
            }
        }
    }

    public enum Kind: String, Sendable {
        case modified = "M", added = "A", deleted = "D", renamed = "R", copied = "C",
             typeChanged = "T", untracked = "U", conflicted = "!"

        public var name: String {
            switch self {
            case .modified: return "Modified"
            case .added: return "Added"
            case .deleted: return "Deleted"
            case .renamed: return "Renamed"
            case .copied: return "Copied"
            case .typeChanged: return "Type changed"
            case .untracked: return "Untracked"
            case .conflicted: return "Conflicted"
            }
        }
    }

    public var group: Group
    public var kind: Kind
    /// Relative to the checkout root, `/`-separated.
    public var path: String
    /// The old path of a rename or copy.
    public var origPath: String?
    /// Lines added / removed; nil for a binary file (or one too big to count).
    public var added: Int?
    public var deleted: Int?

    public init(group: Group, kind: Kind, path: String, origPath: String? = nil, added: Int? = nil, deleted: Int? = nil) {
        self.group = group
        self.kind = kind
        self.path = path
        self.origPath = origPath
        self.added = added
        self.deleted = deleted
    }

    public var id: String { group.rawValue + "/" + path }
    public var isBinary: Bool { added == nil && deleted == nil && kind != .deleted }
}

/// A checkout's pending changes plus how far its branch is from upstream.
public struct GitChangeSet: Equatable, Sendable {
    public var changes: [GitChange]
    /// nil when the branch has no upstream.
    public var ahead: Int?
    public var behind: Int?
    /// False outside a git repository.
    public var isRepo: Bool

    public init(changes: [GitChange] = [], ahead: Int? = nil, behind: Int? = nil, isRepo: Bool = true) {
        self.changes = changes
        self.ahead = ahead
        self.behind = behind
        self.isRepo = isRepo
    }

    public static let empty = GitChangeSet()

    public func changes(in group: GitChange.Group) -> [GitChange] {
        changes.filter { $0.group == group }
    }

    /// Distinct files, a file in two groups counted once.
    public var fileCount: Int { Set(changes.map(\.path)).count }
    public var added: Int { changes.reduce(0) { $0 + ($1.added ?? 0) } }
    public var deleted: Int { changes.reduce(0) { $0 + ($1.deleted ?? 0) } }
}

/// Reads `git status` / `git diff --numstat` for a checkout. `load` runs
/// git synchronously: call it off the main actor. The parsers are pure.
public enum GitChanges {
    /// Untracked files bigger than this aren't read to count their lines.
    static let maxCountedBytes = 2 * 1024 * 1024

    public static func load(checkout: String) -> GitChangeSet {
        // `--no-optional-locks`: status must not rewrite the index, or the
        // write would wake the watcher that asked for this refresh.
        let base = ["--no-optional-locks", "-c", "core.quotePath=false"]
        let status = Worktrees.runGit(
            args: base + ["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"],
            cwd: checkout)
        guard status.exit == 0 else { return GitChangeSet(isRepo: false) }
        var set = parseStatus(status.stdout)
        let staged = parseNumstat(Worktrees.runGit(args: base + ["diff", "--cached", "--numstat", "-z", "-M"], cwd: checkout).stdout)
        let unstaged = parseNumstat(Worktrees.runGit(args: base + ["diff", "--numstat", "-z"], cwd: checkout).stdout)
        for i in set.changes.indices {
            let change = set.changes[i]
            switch change.group {
            case .staged: apply(staged[change.path], to: &set.changes[i])
            case .unstaged, .conflicts: apply(unstaged[change.path], to: &set.changes[i])
            case .untracked:
                let n = countLines(atPath: (checkout as NSString).appendingPathComponent(change.path))
                set.changes[i].added = n
                set.changes[i].deleted = n == nil ? nil : 0
            }
        }
        return set
    }

    private static func apply(_ stat: (Int?, Int?)?, to change: inout GitChange) {
        guard let stat else { return }
        change.added = stat.0
        change.deleted = stat.1
    }

    /// `git status --porcelain=v2 -z --branch` → changes, one per group a
    /// file is in, plus ahead/behind from `# branch.ab`.
    public static func parseStatus(_ output: String) -> GitChangeSet {
        var set = GitChangeSet()
        var fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let record = fields.popFirst() {
            if record.hasPrefix("# branch.ab ") {
                let parts = record.split(separator: " ")
                if parts.count == 4 {
                    set.ahead = Int(parts[2].dropFirst())
                    set.behind = Int(parts[3].dropFirst())
                }
                continue
            }
            guard let type = record.first else { continue }
            switch type {
            case "1", "2":
                // 1 XY sub mH mI mW hH hI path
                // 2 XY sub mH mI mW hH hI Xscore path \0 origPath
                let pieces = record.split(separator: " ", maxSplits: type == "1" ? 8 : 9, omittingEmptySubsequences: false)
                guard pieces.count == (type == "1" ? 9 : 10) else { continue }
                let xy = Array(pieces[1])
                let path = String(pieces[pieces.count - 1])
                let orig = type == "2" ? fields.popFirst() : nil
                guard xy.count == 2 else { continue }
                if let kind = kind(xy[0]) {
                    set.changes.append(GitChange(group: .staged, kind: kind, path: path, origPath: kind == .renamed || kind == .copied ? orig : nil))
                }
                if let kind = kind(xy[1]) {
                    set.changes.append(GitChange(group: .unstaged, kind: kind, path: path))
                }
            case "u":
                // u XY sub m1 m2 m3 mW h1 h2 h3 path
                let pieces = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard pieces.count == 11 else { continue }
                set.changes.append(GitChange(group: .conflicts, kind: .conflicted, path: String(pieces[10])))
            case "?":
                set.changes.append(GitChange(group: .untracked, kind: .untracked, path: String(record.dropFirst(2))))
            default:
                continue
            }
        }
        return set
    }

    private static func kind(_ c: Character) -> GitChange.Kind? {
        switch c {
        case "M": return .modified
        case "A": return .added
        case "D": return .deleted
        case "R": return .renamed
        case "C": return .copied
        case "T": return .typeChanged
        default: return nil
        }
    }

    /// `git diff --numstat -z` → path → (added, deleted); binary files are
    /// (nil, nil). A rename is keyed by its new path.
    public static func parseNumstat(_ output: String) -> [String: (Int?, Int?)] {
        var result: [String: (Int?, Int?)] = [:]
        var fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let record = fields.popFirst() {
            let parts = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let stat = (Int(parts[0]), Int(parts[1]))
            if parts[2].isEmpty {
                // Rename: "a\td\t" \0 old \0 new
                _ = fields.popFirst()
                guard let new = fields.popFirst() else { break }
                result[new] = stat
            } else {
                result[String(parts[2])] = stat
            }
        }
        return result
    }

    /// Lines in a text file; nil when it's binary (a NUL in the first 8 KB)
    /// or too big to read.
    static func countLines(atPath path: String) -> Int? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? Int, size <= maxCountedBytes,
              let data = FileManager.default.contents(atPath: path) else { return nil }
        if data.prefix(8192).contains(0) { return nil }
        if data.isEmpty { return 0 }
        let newlines = data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        return data.last == 0x0A ? newlines : newlines + 1
    }

    // MARK: - Actions

    public static func stage(_ change: GitChange, checkout: String) -> Worktrees.GitResult {
        Worktrees.runGit(args: ["add", "-A", "--"] + [change.path], cwd: checkout)
    }

    public static func unstage(_ change: GitChange, checkout: String) -> Worktrees.GitResult {
        Worktrees.runGit(args: ["restore", "--staged", "--"] + [change.origPath, change.path].compactMap { $0 }, cwd: checkout)
    }

    public static func stageAll(checkout: String) -> Worktrees.GitResult {
        Worktrees.runGit(args: ["add", "-A"], cwd: checkout)
    }

    public static func unstageAll(checkout: String) -> Worktrees.GitResult {
        Worktrees.runGit(args: ["restore", "--staged", "--", "."], cwd: checkout)
    }

    /// Throws away an unstaged edit (back to the index), or moves an
    /// untracked file to the Trash so it can still be recovered.
    public static func discard(_ change: GitChange, checkout: String) -> Worktrees.GitResult {
        switch change.group {
        case .untracked:
            let url = URL(fileURLWithPath: (checkout as NSString).appendingPathComponent(change.path))
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                return Worktrees.GitResult(exit: 0, stdout: "", stderr: "")
            } catch {
                return Worktrees.GitResult(exit: 1, stdout: "", stderr: error.localizedDescription)
            }
        case .unstaged:
            return Worktrees.runGit(args: ["restore", "--", change.path], cwd: checkout)
        case .staged, .conflicts:
            return Worktrees.GitResult(exit: 1, stdout: "", stderr: "only unstaged or untracked changes can be discarded")
        }
    }
}
