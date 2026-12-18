import Foundation

/// What a `CheckoutWatcher` watches in one checkout, and how, so that
/// nothing git ignores is ever watched: `target/`, `node_modules/`,
/// `.build/` and their like stream no events at all.
///
/// - A **spine folder** has an ignored folder somewhere under it (the root
///   nearly always does). It can't be an FSEvents path: FSEvents watches a
///   path recursively and takes at most 8 exclusions, and a checkout has
///   20 to 40 ignored folders. So its entries are followed with kqueue (in
///   the kernel, never through `fseventsd`) and its files one by one.
/// - A **clean folder** is a folder with nothing ignored under it, whose
///   parent is a spine folder. It is one FSEvents path, watched whole.
/// - **Spine files** are the files right inside a spine folder that git
///   doesn't ignore. Each is an FSEvents path (a file path matches only
///   itself: an in-place write, an atomic save and a delete all arrive,
///   a sibling `name.txtX` doesn't), and only for subscribers that want it.
///
/// Ignored files under a clean folder stay watched: only ignored folders
/// make a spine, so a stray `.env` doesn't split its folder. Outside a git
/// repository nothing is known to be ignored and the root is watched whole.
/// Built by `make(root:)`, which runs git: never on main.
public struct WatchPlan: Equatable, Sendable {
    /// Real path, no trailing slash.
    public let root: String
    public let isRepo: Bool
    /// Root-relative paths git ignores (untracked), folders and files, plus
    /// `.git`. A folder that holds a tracked file is not in it.
    public let ignored: Set<String>
    /// Root-relative spine folders; `""` is the root.
    public let spineFolders: Set<String>
    /// Absolute clean folders, each watched whole.
    public let cleanFolders: [String]
    /// Absolute files right inside a spine folder, not ignored.
    public let spineFiles: [String]
    /// The git dir's `index` and `HEAD` (stage, commit, checkout), which
    /// sit under the ignored `.git`, or outside the checkout for a worktree.
    public let gitStateFiles: [String]

    /// Everything watched whole: a folder with no git repository.
    public static func unfiltered(root: String) -> WatchPlan {
        WatchPlan(root: root, isRepo: false, ignored: [], spineFolders: [], cleanFolders: [root],
                  spineFiles: [], gitStateFiles: [])
    }

    /// Asks git what it ignores under `root` (one `git ls-files`, ~0.2 s
    /// on a big monorepo; it doesn't descend into ignored folders) and
    /// lists the spine folders. Blocking.
    public static func make(root: String) -> WatchPlan {
        let result = Worktrees.runGit(
            args: ["--no-optional-locks", "-c", "core.quotePath=false",
                   "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"],
            cwd: root
        )
        guard result.exit == 0 else { return .unfiltered(root: root) }
        var ignored: Set<String> = [".git"]
        var ignoredFolders: Set<String> = []
        for entry in result.stdout.split(separator: "\0") where !entry.isEmpty {
            if entry.hasSuffix("/") {
                let folder = String(entry.dropLast())
                ignored.insert(folder)
                ignoredFolders.insert(folder)
            } else {
                ignored.insert(String(entry))
            }
        }
        if isFolder(root + "/.git") { ignoredFolders.insert(".git") }
        return make(root: root, ignored: ignored, ignoredFolders: ignoredFolders)
    }

    /// The plan for a known ignored set (what `make(root:)` does after git).
    static func make(root: String, ignored: Set<String>, ignoredFolders: Set<String>) -> WatchPlan {
        var spine: Set<String> = [""]
        for folder in ignoredFolders {
            var parent = (folder as NSString).deletingLastPathComponent
            while spine.insert(parent).inserted, !parent.isEmpty {
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        var clean: [String] = []
        var files: [String] = []
        let fm = FileManager.default
        for folder in spine.sorted() {
            let absolute = folder.isEmpty ? root : root + "/" + folder
            guard let names = try? fm.contentsOfDirectory(atPath: absolute) else { continue }
            for name in names.sorted() {
                let relative = folder.isEmpty ? name : folder + "/" + name
                if ignored.contains(relative) || spine.contains(relative) { continue }
                if isFolder(absolute + "/" + name) {
                    clean.append(absolute + "/" + name)
                } else {
                    files.append(absolute + "/" + name)
                }
            }
        }
        return WatchPlan(root: root, isRepo: true, ignored: ignored, spineFolders: spine,
                         cleanFolders: clean, spineFiles: files, gitStateFiles: gitStateFiles(root: root))
    }

    /// `<git dir>/index` and `<git dir>/HEAD`: `.git` is a folder in a main
    /// checkout and a `gitdir: …` file in a linked worktree.
    static func gitStateFiles(root: String) -> [String] {
        let dotGit = root + "/.git"
        var gitDir: String?
        if isFolder(dotGit) {
            gitDir = dotGit
        } else if let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
                  let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) {
            let path = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            gitDir = path.hasPrefix("/") ? path : root + "/" + path
        }
        guard let gitDir else { return [] }
        let real = realPath(gitDir)
        return [real + "/index", real + "/HEAD"]
    }

    /// The spine folders as absolute paths.
    var absoluteSpineFolders: [String] {
        spineFolders.sorted().map { $0.isEmpty ? root : root + "/" + $0 }
    }

    /// True when something ignored before is watched now and still on
    /// disk: its changes while it was ignored were never seen.
    func unignores(from old: WatchPlan) -> Bool {
        let fm = FileManager.default
        return old.ignored.subtracting(ignored).contains { fm.fileExists(atPath: root + "/" + $0) }
    }

    /// A folder (not a link to one: FSEvents and kqueue don't follow links).
    static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// `realpath(3)`, which keeps the `/private` FSEvents reports (knowledge
    /// `resolve-symlinks-with-realpath`).
    public static func realPath(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let resolved = realpath(trimmed, nil) else { return trimmed }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
