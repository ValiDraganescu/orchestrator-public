import Foundation

/// The Video tab's agents: one per video, its folder the video workspace
/// (`VideoHome.path`: its tools, its skill, its notes), so leaving a video
/// and coming back finds the same conversation.
///
/// **A video for a project has its agent among that project's terminals**,
/// as a PR reviewer is (`VideoProjectLink`): it talks on the project's
/// socket, so the docs_*, artifact_*, db_* and agent tools answer for that
/// project, and it runs on the project's Claude profile with its docs
/// folder. It has no worktree, so the Projects tab lists it with the main
/// checkout's agents; never give it one (the Projects tab would offer to
/// remove the video workspace as a worktree). A video for no project has
/// its agent under `videoRoot`.
///
/// Which agent is whose is kept in `UserDefaults` (`videoAgents`): the
/// video's name, or `newVideoKey` for the agent of a new video that has no
/// folder yet ("" for no project, `new:<project id>` for one).
public extension TerminalStore {
    static func newVideoKey(_ project: RootProject?) -> String { project.map { "new:\($0.id.uuidString)" } ?? "" }

    private func videoAgentKey(_ video: String, _ project: RootProject?) -> String {
        video.isEmpty ? Self.newVideoKey(project) : video
    }

    /// The video's agent, wherever it is. Pure read (render-safe).
    func videoAgent(for video: String, in project: RootProject?) -> TerminalSession? {
        guard let id = VideoAgentMap.ids[videoAgentKey(video, project)].flatMap(UUID.init(uuidString:)) else { return nil }
        return findSession(id)
    }

    /// The video `session` is the agent of ("" for a new video), nil when it
    /// is no video's. Render-safe (the map is kept in memory).
    func video(ofAgent session: TerminalSession) -> String? {
        let id = session.id.uuidString
        guard let key = VideoAgentMap.ids.first(where: { $0.value == id })?.key else { return nil }
        return key.isEmpty || key.hasPrefix("new:") ? "" : key
    }

    /// The video's agent, started if it has none, resumed if paused, moved
    /// to `project` (with its conversation when the profile allows) when it
    /// works for another. Event paths only: it sets the workspace up (git,
    /// hooks).
    @discardableResult
    func openVideoAgent(for video: String, in project: RootProject?) -> TerminalSession {
        let home = project ?? ensureVideoRoot()
        if project != nil { VideoHome.provision() }
        if let existing = videoAgent(for: video, in: project) {
            if existing.projectID == home.id {
                resumeVideoAgent(existing, in: home, after: 0)
                return existing
            }
            // The video changed projects: the agent follows, and so does
            // its conversation once the old one has let go of it.
            let conversation = existing.claudeSessionID
            remove(existing)
            let moved = makeVideoAgent(video, in: home, project: project, conversation: conversation)
            resumeVideoAgent(moved, in: home, after: 1)
            return moved
        }
        let session = makeVideoAgent(video, in: home, project: project, conversation: nil)
        resumeVideoAgent(session, in: home, after: 0)
        return session
    }

    /// The agent that was started without a video made one: it is that video's now.
    func adoptNewVideoAgent(for video: String, from project: RootProject?) {
        guard videoAgent(for: video, in: project) == nil,
              let id = VideoAgentMap.ids.removeValue(forKey: Self.newVideoKey(project)) else { return }
        VideoAgentMap.ids[video] = id
        (project ?? videoRoot)?.objectWillChange.send()
    }

    /// Close the video's conversation and start another.
    func restartVideoAgent(for video: String, in project: RootProject?) {
        if let old = videoAgent(for: video, in: project) { remove(old) }
        VideoAgentMap.ids.removeValue(forKey: videoAgentKey(video, project))
        openVideoAgent(for: video, in: project)
    }

    private func makeVideoAgent(_ video: String, in home: RootProject, project: RootProject?, conversation: String?) -> TerminalSession {
        let title = video.isEmpty ? "New video" : project == nil ? video : "Video: \(video)"
        let session = TerminalSession(projectID: home.id, projectSocketPath: home.controlSocketPath, parent: nil, initialCwd: VideoHome.path,
                                      customTitle: uniqueDisplayTitle(proposed: title, inProjectID: home.id) ?? title,
                                      kind: .claude, narrationMode: defaultNarrationMode)
        if let conversation,
           ClaudeTerminal.resolveResumeID(persistedID: conversation, cwd: VideoHome.path, configDir: claudeConfigDir(forProjectID: home.id)) != nil {
            session.claudeSessionID = conversation
            armFirstPrompt(Self.movedNote(video, project), on: session)
        } else {
            armFirstPrompt(video.isEmpty ? Self.newVideoBrief(project) : Self.brief(video, project), on: session)
        }
        home.children.append(session)
        home.objectWillChange.send()
        VideoAgentMap.ids[videoAgentKey(video, project)] = session.id.uuidString
        scheduleSave()
        return session
    }

    private func resumeVideoAgent(_ session: TerminalSession, in home: RootProject, after seconds: Double) {
        guard !session.isRunning else { return }
        Task { @MainActor [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard let self, !session.isRunning, home.children.contains(where: { $0.id == session.id }) else { return }
            self.wireAndResume(session)
        }
    }

    private func ensureVideoRoot() -> RootProject {
        let root: RootProject
        if let existing = videoRoot {
            root = existing
        } else {
            root = RootProject(cwd: VideoHome.path, customTitle: "Video")
            videoRoot = root
            onRootAdded?(root)
        }
        VideoHome.provision()
        return root
    }

    /// One sentence on the project, for the briefs.
    private static func about(_ project: RootProject) -> String {
        "It is for the project \(project.displayTitle) (\(project.cwd)): its docs, knowledge, features, artifacts and Project tree answer through your docs_* and artifact_* tools, and its agents through list_agents (the skill's \"When the video is for a project\")."
    }

    private static func brief(_ video: String, _ project: RootProject?) -> String {
        let line = project.map { " " + about($0) } ?? ""
        return "We work on the video in projects/\(video).\(line) Load the orc-video-creator skill and read its edit.json, then tell me in one line that you are ready and wait."
    }

    private static func newVideoBrief(_ project: RootProject?) -> String {
        let line = project.map { " " + about($0) } ?? ""
        return "We are going to make a new video.\(line) Load the orc-video-creator skill, then ask me in one line what it is about and which files to use. Make its folder in projects/ as soon as you know."
    }

    /// Typed into the conversation that followed its video to another project.
    private static func movedNote(_ video: String, _ project: RootProject?) -> String {
        guard let project else {
            return "The video projects/\(video) is no longer for a project: your docs_* and artifact_* tools now answer for the video workspace. Say in one line that you have it and wait."
        }
        return "The video projects/\(video) is now for another project. \(about(project)) Say in one line that you have it and wait."
    }
}

/// `videoAgents` in `UserDefaults`, kept in memory so the Projects tab can
/// ask which tabs are video agents while it draws.
@MainActor
private enum VideoAgentMap {
    static let key = "videoAgents"
    private static var cached: [String: String]?

    static var ids: [String: String] {
        get {
            if let cached { return cached }
            let read = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
            cached = read
            return read
        }
        set {
            cached = newValue
            UserDefaults.standard.set(newValue, forKey: key)
        }
    }
}
