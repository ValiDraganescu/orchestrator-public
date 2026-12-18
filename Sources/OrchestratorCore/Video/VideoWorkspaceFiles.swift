import Foundation
import OrchestratorShared

/// The files the app ships into the video workspace (`Resources/video-workspace`):
/// its `CLAUDE.md` and `.gitignore`, the agent's `tools/` and the
/// `orc-video-creator` skill. Kept current like the default skills
/// (`DefaultSkillsSync.syncFiles`): a missing file is written, an older
/// shipped version nobody changed is replaced (its hash is in
/// `video-workspace/shipped-hashes.txt`, kept by `scripts/skill-hashes.sh`),
/// and a file the agent changed stays as it is. A shipped file the app no
/// longer has is removed from `tools/` and the skill's folder when it is
/// unedited. What changed is committed in the workspace's git, so the agent
/// sees it in the log and the Versions menu is not confused.
public enum VideoWorkspaceFiles {
    /// The folders where a file the app dropped is removed (when unedited).
    static let sweptFolders = ["tools", ".claude/skills/orc-video-creator"]

    static let files: [DefaultSkills.File] = load()

    static let shippedHashes: Set<String> = {
        guard let url = Bundle.coreResources.url(forResource: "shipped-hashes", withExtension: "txt", subdirectory: "video-workspace"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).map(String.init).filter { $0.count == 40 && !$0.hasPrefix("#") })
    }()

    /// Brings `root`'s shipped files up to this app's version and commits
    /// the change. File I/O and one `git` run when something changed: an
    /// event path (provisioning), never a view body.
    @discardableResult
    public static func sync(root: String) -> DefaultSkillsSync.Outcome {
        var outcome = DefaultSkillsSync.Outcome()
        guard !files.isEmpty else { return outcome }
        DefaultSkillsSync.syncFiles(files, into: root, shippedHashes: shippedHashes, outcome: &outcome)
        for folder in sweptFolders {
            let prefix = folder + "/"
            let kept = Set(files.map(\.relativePath).filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
            DefaultSkillsSync.removeDropped(in: (root as NSString).appendingPathComponent(folder), keeping: kept,
                                            shippedHashes: shippedHashes, outcome: &outcome)
        }
        guard !outcome.changed.isEmpty else { return outcome }
        Log.info("VideoWorkspaceFiles: added \(outcome.added.count), updated \(outcome.updated.count), removed \(outcome.removed.count); kept \(outcome.keptEdited.count) the agent changed")
        if FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git")) {
            let paths = outcome.changed.map { $0.hasPrefix(root + "/") ? String($0.dropFirst(root.count + 1)) : $0 }
            _ = Worktrees.runGit(args: ["add", "-A", "--"] + paths, cwd: root)
            let message = "Tools, skill and notes from \(AppSupportNamespace.name): \(outcome.added.count) added, \(outcome.updated.count) updated, \(outcome.removed.count) removed"
            let r = Worktrees.runGit(args: ["commit", "-q", "-m", message, "--"] + paths, cwd: root)
            if r.exit != 0 { Log.info("VideoWorkspaceFiles: commit failed: \(r.stderr)") }
        }
        return outcome
    }

    /// Every regular file under the bundle's `video-workspace/`, hidden ones
    /// included (`.gitignore`, `.claude/`), with its exec bit.
    private static func load() -> [DefaultSkills.File] {
        guard let dir = Bundle.coreResources.url(forResource: "video-workspace", withExtension: nil) else {
            Log.info("VideoWorkspaceFiles: no video-workspace in the app's resources")
            return []
        }
        let root = dir.standardizedFileURL.path
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [DefaultSkills.File] = []
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  !["shipped-hashes.txt", ".DS_Store"].contains(url.lastPathComponent),
                  let content = try? Data(contentsOf: url) else { continue }
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(root + "/") else { continue }
            out.append(DefaultSkills.File(relativePath: String(full.dropFirst(root.count + 1)), content: content,
                                          isExecutable: fm.isExecutableFile(atPath: full)))
        }
        return out.sorted { $0.relativePath < $1.relativePath }
    }
}
