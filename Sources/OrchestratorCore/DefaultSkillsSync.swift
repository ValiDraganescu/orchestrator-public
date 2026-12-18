import CryptoKit
import Foundation

/// Brings a project's copies of the bundled default skills
/// (`<projectRoot>/.claude/skills/<name>/…`) up to the running app's version.
///
/// Per file:
/// - missing → written;
/// - same bytes as the bundled file → nothing;
/// - an older shipped version nobody edited (its git blob hash is in
///   `DefaultSkills.shippedHashes`) → replaced with the bundled file;
/// - anything else is the user's edit → left alone (unless `overwriteEdited`,
///   the Force Re-initialize action).
///
/// A file in a bundled skill's folder that the bundle no longer has (renamed
/// or dropped in an update) is removed when it is an unedited shipped version;
/// a file the user wrote or edited there stays.
///
/// Pure file I/O, no subprocess, safe off the main actor. It runs inside
/// `ProjectInitializer.initialize`, and in the background for every open
/// project at launch and for an agent's start directory on launch
/// (`syncInBackground`), so a skill added or changed in an app update
/// reaches projects that were added long ago.
public enum DefaultSkillsSync {
    public struct Outcome: Equatable, Sendable {
        /// Files that did not exist and were written.
        public var added: [String] = []
        /// Unedited older shipped versions replaced with the bundled file
        /// (with `overwriteEdited`, edited copies too).
        public var updated: [String] = []
        /// Files whose content is the user's own, left as they are.
        public var keptEdited: [String] = []

        /// Unedited shipped files the bundle no longer has, deleted.
        public var removed: [String] = []

        public var changed: [String] { added + updated + removed }
    }

    @discardableResult
    public static func sync(
        projectRoot: String,
        skills: [DefaultSkills.Skill] = DefaultSkills.all,
        shippedHashes: Set<String> = DefaultSkills.shippedHashes,
        overwriteEdited: Bool = false
    ) -> Outcome {
        var outcome = Outcome()
        let skillsDir = (projectRoot as NSString).appendingPathComponent(".claude/skills")
        for skill in skills {
            let skillDir = (skillsDir as NSString).appendingPathComponent(skill.name)
            syncFiles(skill.files, into: skillDir, shippedHashes: shippedHashes, overwriteEdited: overwriteEdited, outcome: &outcome)
            removeDropped(in: skillDir, keeping: Set(skill.files.map(\.relativePath)), shippedHashes: shippedHashes, outcome: &outcome)
        }
        return outcome
    }

    /// The per-file rule above for `files` under `dir` (their paths are
    /// relative to it). Also used for the video workspace (`VideoWorkspaceFiles`).
    static func syncFiles(_ files: [DefaultSkills.File], into dir: String, shippedHashes: Set<String>,
                          overwriteEdited: Bool = false, outcome: inout Outcome) {
        let fm = FileManager.default
        for entry in files {
            let file = (dir as NSString).appendingPathComponent(entry.relativePath)
            let exists = fm.fileExists(atPath: file)
            if exists {
                // An unreadable file is treated as the user's: never clobber what we can't compare.
                guard let current = try? Data(contentsOf: URL(fileURLWithPath: file)) else {
                    outcome.keptEdited.append(file)
                    continue
                }
                if current == entry.content {
                    // Same bytes; a lost exec bit is put back.
                    if entry.isExecutable, !fm.isExecutableFile(atPath: file) {
                        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
                    }
                    continue
                }
                if !overwriteEdited, !shippedHashes.contains(blobHash(current)) {
                    outcome.keptEdited.append(file)
                    continue
                }
            }
            do {
                try fm.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                // Raw bytes: skill files may be binary (orc-app-store-screenshots' mockup.png).
                try entry.content.write(to: URL(fileURLWithPath: file), options: .atomic)
                if entry.isExecutable {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
                }
                if exists { outcome.updated.append(file) } else { outcome.added.append(file) }
            } catch {
                Log.info("DefaultSkillsSync: write \(file) failed: \(error)")
            }
        }
    }

    /// Deletes the files under `skillDir` that the bundled skill no longer
    /// has, when their content is a shipped version (so nobody edited them).
    /// `bundled` paths are relative to `skillDir`.
    static func removeDropped(in skillDir: String, keeping bundled: Set<String>, shippedHashes: Set<String>, outcome: inout Outcome) {
        let fm = FileManager.default
        guard let walker = fm.enumerator(atPath: skillDir) else { return }
        for case let relative as String in walker {
            guard !bundled.contains(relative) else { continue }
            let file = (skillDir as NSString).appendingPathComponent(relative)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: file, isDirectory: &isDir), !isDir.boolValue,
                  let attributes = try? fm.attributesOfItem(atPath: file), attributes[.type] as? FileAttributeType == .typeRegular,
                  let current = try? Data(contentsOf: URL(fileURLWithPath: file)),
                  shippedHashes.contains(blobHash(current)) else { continue }
            do {
                try fm.removeItem(atPath: file)
                outcome.removed.append(file)
            } catch {
                Log.info("DefaultSkillsSync: remove \(file) failed: \(error)")
            }
        }
    }

    /// Syncs each directory once per app run, on one detached utility task.
    /// With `onlyInitialized`, a directory without `.claude/skills` is
    /// skipped: an agent can start in any folder, and only a project or
    /// worktree the app set up gets the skills. A directory that no longer
    /// exists is always skipped.
    public static func syncInBackground(projectRoots: [String], onlyInitialized: Bool = false) {
        let fresh = claim(projectRoots)
        guard !fresh.isEmpty else { return }
        Task.detached(priority: .utility) {
            for root in fresh {
                guard shouldSync(root, onlyInitialized: onlyInitialized) else { continue }
                let outcome = sync(projectRoot: root)
                if !outcome.changed.isEmpty {
                    Log.info("DefaultSkillsSync: \(root): added \(outcome.added.count), updated \(outcome.updated.count), removed \(outcome.removed.count) skill file(s)")
                }
            }
        }
    }

    static func shouldSync(_ root: String, onlyInitialized: Bool) -> Bool {
        var isDir: ObjCBool = false
        let probe = onlyInitialized ? (root as NSString).appendingPathComponent(".claude/skills") : root
        return FileManager.default.fileExists(atPath: probe, isDirectory: &isDir) && isDir.boolValue
    }

    /// The hash git gives a file's content (`git hash-object`), which is
    /// what `scripts/skill-hashes.sh` records.
    public static func blobHash(_ content: Data) -> String {
        var sha = Insecure.SHA1()
        sha.update(data: Data("blob \(content.count)\0".utf8))
        sha.update(data: content)
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var claimed: Set<String> = []

    /// The roots not synced yet in this run, now marked as taken.
    private static func claim(_ roots: [String]) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return roots.filter { claimed.insert($0).inserted }
    }
}

extension DefaultSkills {
    /// Git blob hashes of every version of every bundled skill file we ever
    /// shipped (`Resources/default-skills/shipped-hashes.txt`, kept by
    /// `scripts/skill-hashes.sh`; `make lint` fails when a bundled file is
    /// not in it).
    public static let shippedHashes: Set<String> = {
        guard let url = Bundle.coreResources.url(forResource: "shipped-hashes", withExtension: "txt", subdirectory: "default-skills"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).map(String.init).filter { $0.count == 40 && !$0.hasPrefix("#") })
    }()
}
