import Foundation
import OrchestratorShared

/// The video workspace: the folder the Video tab's agents work in, like the
/// Assistant's home. `~/Library/Application Support/<AppName>/video/` holds
/// the agent's tools (`tools/`), its `orc-video-creator` skill and one folder per video
/// (`projects/<name>/edit.json`). The app ships the tools and the skill
/// (`VideoWorkspaceFiles`); the agent owns all of it from then on, and the
/// app only reads the edit and shows it.
public enum VideoHome {
    public static var path: String {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.homeDirectoryForCurrentUser
        return base.appendingPathComponent(AppSupportNamespace.name, isDirectory: true)
            .appendingPathComponent("video", isDirectory: true).path
    }

    public static func projectPath(_ name: String) -> String { "\(path)/projects/\(name)" }
    public static func editPath(_ name: String) -> String { "\(projectPath(name))/edit.json" }
    public static func finalPath(_ name: String) -> String { "\(projectPath(name))/renders/\(name).mp4" }
    /// A video's scenes' files (`scenes/<scene>.json`), when it has scenes.
    public static func scenesPath(_ name: String) -> String { "\(projectPath(name))/scenes" }

    /// When the edit last changed: `edit.json` or a scene's file (or the
    /// scenes' folder, for one removed). A few stats; fine every half second.
    public static func editModified(_ name: String) -> Date? {
        let folder = scenesPath(name)
        var dates = [modified(editPath(name)), modified(folder)]
        for file in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where file.hasSuffix(".json") {
            dates.append(modified("\(folder)/\(file)"))
        }
        return dates.compactMap { $0 }.max()
    }
    /// What the agent last offered the user for a video (`tools/stock propose`, `tools/sfx propose`).
    public static func proposalPath(_ name: String) -> String { "\(path)/cache/proposals/\(name).json" }

    /// The videos (folders with an `edit.json`), the last edited first.
    public static func projects() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "\(path)/projects")) ?? []
        return names.compactMap { name in modified(editPath(name)).map { (name, $0) } }
            .sorted { $0.1 > $1.1 }.map(\.0)
    }

    public static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// Folder, git, the standard project setup (hooks, skills) and the files
    /// the app ships into it (`VideoWorkspaceFiles`: tools, the
    /// `orc-video-creator` skill, the notes). Additive.
    /// Spawns `git`: event paths only, never a view body.
    @MainActor
    public static func provision() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: "\(path)/projects", withIntermediateDirectories: true)
        if !fm.fileExists(atPath: "\(path)/.git") {
            let r = Worktrees.runGit(args: ["init"], cwd: path)
            if r.exit != 0 { Log.info("VideoHome: git init failed: \(r.stderr)") }
        }
        ProjectInitializer.initialize(projectRoot: path)
        VideoWorkspaceFiles.sync(root: path)
    }
}
