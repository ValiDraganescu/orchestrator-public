import Foundation

/// The project a video is for: `projects/<video>/project.json` in the video
/// workspace, in git, so the agent reads it and it outlives a reinstall. No
/// file: the video is for no project. The app writes it (a new video made
/// while the Video tab shows a project, Move to Project); the agent only
/// reads it.
public struct VideoProjectLink: Codable, Equatable, Sendable {
    /// The project's id (`RootProject.id`).
    public var id: String
    public var name: String
    /// Its main checkout: found again by this when the project was removed
    /// and added back (a new id).
    public var path: String

    public init(id: String, name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }

    @MainActor
    public init(root: RootProject) {
        self.init(id: root.id.uuidString, name: root.displayTitle, path: root.cwd)
    }

    /// The project it names among `roots`: by id, else by its folder.
    @MainActor
    public func root(in roots: [RootProject]) -> RootProject? {
        if let hit = roots.first(where: { $0.id.uuidString == id }) { return hit }
        let wanted = Self.normalize(path)
        return roots.first { Self.normalize($0.cwd) == wanted }
    }

    private static func normalize(_ path: String) -> String {
        var p = (path as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

public extension VideoHome {
    static func linkPath(_ video: String) -> String { "\(projectPath(video))/project.json" }

    /// Reads the file: event paths only, never a view body.
    static func link(of video: String) -> VideoProjectLink? {
        guard let data = FileManager.default.contents(atPath: linkPath(video)) else { return nil }
        return try? JSONDecoder().decode(VideoProjectLink.self, from: data)
    }

    /// Writes (or, for nil, removes) the video's `project.json` and commits
    /// the change in the workspace, off the main thread.
    static func setLink(_ link: VideoProjectLink?, for video: String) {
        let path = linkPath(video), file = "projects/\(video)/project.json"
        if let link {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(link) else { return }
            try? (data + Data("\n".utf8)).write(to: URL(fileURLWithPath: path), options: .atomic)
        } else {
            try? FileManager.default.removeItem(atPath: path)
        }
        let message = link.map { "\(video) is for the project \($0.name)" } ?? "\(video) is for no project"
        let root = Self.path
        Task.detached {
            _ = Worktrees.runGit(args: ["add", "-A", "--", file], cwd: root)
            _ = Worktrees.runGit(args: ["commit", "-m", message, "--", file], cwd: root)
        }
    }
}
