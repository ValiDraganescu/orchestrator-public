import AVFoundation
import Combine
import OrchestratorCore
import OrchestratorShared
import OrchestratorVideo
import SwiftUI

/// The Video tab's model: which video is open, its edit as the agent last
/// saved it, the player, the versions and the final file. One per app, so a
/// video is where you left it after a trip to another tab or video.
@MainActor
final class VideoStudio: ObservableObject {
    static let shared = VideoStudio()

    enum View: String { case video, footage }

    struct Version: Identifiable, Equatable {
        let id: String
        let title: String
        let when: String
    }

    enum FinalFile: Equatable { case none, outdated, ready, making, failed(String) }

    /// Where the user was in one video, and the scene they were looking at alone.
    private struct Place { var source: String?; var time = 0.0; var view = View.video; var zoom = 1.0; var focus: String? }

    /// The project whose videos the tab shows (its picker, like Pull
    /// Requests'); nil: the videos for no project.
    @Published private(set) var scope: UUID?
    /// The videos for `scope`, the last edited first.
    @Published private(set) var projects: [String] = []
    /// The open video's folder name; "" is a new one that has no folder yet.
    @Published private(set) var project: String?
    @Published private(set) var edit: VideoEdit?
    @Published private(set) var reel = VideoReel.empty
    /// What the video draws over the main picture (the layers, and where each
    /// starts), for the timeline's lanes. Nil in the footage view.
    @Published private(set) var scene: VideoScene?
    /// The length of what is shown: layers may run past the last clip.
    var duration: Double { max(reel.duration, scene?.duration ?? 0) }
    /// The finished video's length, whichever view is shown.
    @Published private(set) var videoLength = 0.0
    /// How many layer lanes the timeline draws (it grows by them).
    @Published private(set) var layerLanes = 0
    @Published private(set) var index: [String: VideoSourceIndex] = [:]
    @Published private(set) var view = View.video
    @Published private(set) var versions: [Version] = []
    /// The earlier version on screen, nil for the video as it is now.
    @Published private(set) var shownVersion: Version?
    @Published private(set) var finalFile = FinalFile.none
    @Published private(set) var problem: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var current: VideoReel.Piece?
    @Published var zoom = 1.0
    /// What the agent last offered for this video to pick from (`VideoProposal`), unless put away.
    @Published private(set) var proposal: VideoProposal?
    /// The scene shown alone (a video with scenes): the player plays it, the
    /// timeline shows it, Versions are its own. Nil: the whole video.
    @Published private(set) var focus: String?

    /// The scene shown alone, where it is now (the video view only: the footage has no scenes).
    var focusSpan: VideoSceneSpan? { view == .video ? focus.flatMap { edit?.span(named: $0) } : nil }

    /// The closest zoom: the whole video at 1, words readable well before this.
    static let maxZoom = 64.0

    let player = AVPlayer()
    /// The workspace's files (every video's folder, the tools, `.claude`
    /// with the skills), for the Files pane. One for all videos: opening a
    /// video unfolds its folder and leaves the rest as it was.
    let files = FileTreeModel(rootPath: VideoHome.path)
    let thumbnails = VideoThumbnails()
    /// Called 30 times a second while playing: the timeline's playhead and
    /// the time label are AppKit views that move with it, no SwiftUI update.
    var onTime: [ObjectIdentifier: (Double) -> Void] = [:]
    private(set) var time = 0.0

    /// The player's composition, kept with the item it feeds.
    private var build: VideoBuild?
    private var places: [String: Place] = [:]
    /// Every video in the workspace, and the project each is for (its `project.json`).
    private var all: [String] = []
    private var links: [String: VideoProjectLink] = [:]
    /// Per video, the proposal put away (its `made`): it stays hidden until the agent proposes again.
    private var putAway: [String: Double] = [:]
    private var seen: [String: Date?] = [:]
    private var generation = 0
    private var indexing = false
    /// Videos whose final file is being made.
    private var making: Set<String> = []
    private var bag: Set<AnyCancellable> = []
    /// The last open video, per project ("" for no project): a place keeps where you were.
    private static let lastKey = "videoLastByScope", scopeKey = "videoScope"

    private init() {
        player.actionAtItemEnd = .pause
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.moved(to: t.seconds) }
        }
        player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isPlaying = $0 != .paused }.store(in: &bag)
    }

    // MARK: Which video

    /// Runs while the tab shows: reads what changed on disk every half
    /// second (three file dates), so the agent's edit shows as it is saved.
    func follow() async {
        if project == nil {
            scope = UserDefaults.standard.string(forKey: Self.scopeKey).flatMap(UUID.init(uuidString:))
            // A project removed since: its videos are for no project now.
            if scope != nil, scopeRoot == nil { scope = nil }
            loadVideos()
            openLast()
        }
        while !Task.isCancelled {
            refresh()
            try? await Task.sleep(for: .milliseconds(500))
        }
        player.pause()
    }

    // MARK: Which project

    /// The project the tab shows, among the app's projects.
    var scopeRoot: RootProject? {
        guard let scope else { return nil }
        return TerminalStoreLink.store?.roots.first { $0.id == scope }
    }

    /// Who the open video's agent is: changes with the video and the project.
    var agentKey: String { "\(scope?.uuidString ?? "")/\(project ?? "-")" }

    /// The project a video is for, when it is one of the app's projects.
    func root(of video: String) -> RootProject? {
        guard let link = links[video], let roots = TerminalStoreLink.store?.roots else { return nil }
        return link.root(in: roots)
    }

    /// Show another project's videos, at the one last open there.
    func setScope(_ id: UUID?) {
        guard id != scope else { return }
        rememberPlace()
        scope = id
        UserDefaults.standard.set(id?.uuidString, forKey: Self.scopeKey)
        projects = all.filter { root(of: $0)?.id == scope }
        project = nil
        openLast()
    }

    /// The open video is for `target` now (nil: for no project). Its agent
    /// follows (`TerminalStore.openVideoAgent`, from the screen), and the
    /// tab goes with it.
    func move(to target: RootProject?) {
        guard let project, !project.isEmpty, root(of: project)?.id != target?.id else { return }
        let link = target.map(VideoProjectLink.init(root:))
        VideoHome.setLink(link, for: project)
        links[project] = link
        rememberPlace()
        scope = target?.id
        UserDefaults.standard.set(scope?.uuidString, forKey: Self.scopeKey)
        projects = all.filter { root(of: $0)?.id == scope }
        setLast(project)
    }

    /// Land on a video from elsewhere (a video agent's tab in Projects).
    func reveal(_ video: String, in id: UUID?) {
        setScope(id)
        if !video.isEmpty, all.contains(video) { open(video) }
    }

    private func loadVideos() {
        all = VideoHome.projects()
        links = Dictionary(all.compactMap { name in VideoHome.link(of: name).map { (name, $0) } }, uniquingKeysWith: { first, _ in first })
        projects = all.filter { root(of: $0)?.id == scope }
    }

    /// The video last open in the shown project. A project with no videos
    /// opens none (its agent starts only with New Video, so looking through
    /// the projects starts no agents); the videos for no project open a new
    /// one, as the tab always did.
    private func openLast() {
        let last = (UserDefaults.standard.dictionary(forKey: Self.lastKey) as? [String: String])?[scope?.uuidString ?? ""]
        if let name = projects.first(where: { $0 == last }) ?? projects.first {
            open(name)
        } else if scope == nil {
            open("")
        } else {
            rememberPlace()
            player.pause()
            player.replaceCurrentItem(with: nil)
            project = nil
            (edit, reel, index, versions, shownVersion, problem, current, proposal, finalFile) = (nil, .empty, [:], [], nil, nil, nil, nil, .none)
        }
    }

    private func setLast(_ name: String) {
        var last = UserDefaults.standard.dictionary(forKey: Self.lastKey) as? [String: String] ?? [:]
        last[scope?.uuidString ?? ""] = name
        UserDefaults.standard.set(last, forKey: Self.lastKey)
    }

    func open(_ name: String) {
        guard name != project else { return }
        rememberPlace()
        player.pause()
        player.replaceCurrentItem(with: nil)
        project = name
        setLast(name)
        let place = places[name] ?? Place()
        if !name.isEmpty { files.expandToShow([VideoHome.editPath(name)]) }
        (edit, reel, index, versions, shownVersion, problem, current, proposal) = (nil, .empty, [:], [], nil, nil, nil, nil)
        (view, zoom, seen, time, finalFile, focus) = (place.view, place.zoom, [:], 0, .none, place.focus)
        refresh()
    }

    private func rememberPlace() {
        guard let project else { return }
        let piece = reel.piece(at: time)
        places[project] = Place(source: piece?.src, time: piece?.sourceTime(time) ?? 0, view: view, zoom: zoom, focus: focus)
    }

    private func refresh() {
        let names = VideoHome.projects()
        if names != all {
            let added = names.first { !all.contains($0) }
            loadVideos()
            // The video the new-video agent was asked for now has a folder:
            // it is for the project the tab shows.
            if project == "", let added {
                let target = scopeRoot
                if let target, links[added] == nil {
                    let link = VideoProjectLink(root: target)
                    VideoHome.setLink(link, for: added)
                    links[added] = link
                    projects = all.filter { root(of: $0)?.id == scope }
                }
                TerminalStoreLink.store?.adoptNewVideoAgent(for: added, from: target)
                open(added)
                return
            }
        }
        guard let project, !project.isEmpty else { return }
        if changed("edit:\(project)", VideoHome.editModified(project)) {
            loadVersions()
            if shownVersion == nil { loadEdit() }
            updateFinalFile()
        }
        if changed("\(VideoHome.projectPath(project))/sources.json") { loadIndex() }
        if changed(VideoHome.finalPath(project)) { updateFinalFile() }
        if changed(VideoHome.proposalPath(project)) { loadProposal() }
    }

    // MARK: Proposals

    private func loadProposal() {
        guard let project, !project.isEmpty else { proposal = nil; return }
        let found = VideoProposal.load(VideoHome.proposalPath(project))
        proposal = found.flatMap { $0.video == project && !$0.items.isEmpty && putAway[project] != $0.made ? $0 : nil }
    }

    func dismissProposal() {
        guard let project, let proposal else { return }
        putAway[project] = proposal.made
        self.proposal = nil
    }

    /// Tells the agent which one: typed into its prompt, unsent.
    func choose(_ item: VideoProposal.Item) {
        player.pause()
        tell?(item.choice)
    }

    private func changed(_ path: String) -> Bool { changed(path, VideoHome.modified(path)) }

    private func changed(_ key: String, _ now: Date?) -> Bool {
        if let before = seen[key], before == now { return false }
        seen[key] = .some(now)
        return true
    }

    // MARK: The edit

    private func loadEdit() {
        guard let project else { return }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: VideoHome.editPath(project)))
            show(try Self.decode(data, project, scene: Self.onDisk(project)))
        } catch let failure as VideoEdit.SceneFailure {
            problem = "The scene “\(failure.scene)” can't be read right now. The agent may still be writing it."
        } catch {
            // Half-written or wrong: keep what is on screen and say so.
            problem = "The edit file can't be read right now. The agent may still be writing it."
        }
    }

    /// An edit as the engine reads it: relative paths start in the video's
    /// folder, and its scenes' files come from `scene` (disk, or a version).
    private static func decode(_ data: Data, _ project: String, scene read: (String) throws -> Data?) throws -> VideoEdit {
        try VideoEdit.decode(data, folder: VideoHome.projectPath(project), scene: read)
    }

    /// A scene's file as it is now (`scenes/<name>.json`, from the video's folder).
    private static func onDisk(_ project: String) -> (String) -> Data? {
        { FileManager.default.contents(atPath: "\(VideoHome.projectPath(project))/\($0)") }
    }

    private func show(_ new: VideoEdit) {
        if let focus, new.span(named: focus) == nil { self.focus = nil; loadVersions() }
        if edit == nil, let project, let place = places[project] {
            edit = new
            rebuild(keeping: place.source.map { ($0, place.time) })
        } else {
            let piece = reel.piece(at: time)
            edit = new
            rebuild(keeping: piece.map { ($0.src, $0.sourceTime(time)) })
        }
        if Set(new.sources.values.map(new.resolve)) != Set(index.values.map(\.path)) { makeIndex() }
    }

    func setView(_ new: View) {
        guard new != view else { return }
        let piece = reel.piece(at: time)
        view = new
        rebuild(keeping: piece.map { ($0.src, $0.sourceTime(time)) })
    }

    /// New player content for the edit and view, at the same moment of the
    /// footage as before.
    private func rebuild(keeping moment: (src: String, time: Double)?) {
        guard let edit else { return }
        let next = view == .video ? VideoReel.video(edit) : VideoReel.footage(edit, durations: index.mapValues(\.duration))
        let found = moment.flatMap { next.time(of: $0.time, in: $0.src) } ?? 0
        // A scene shown alone: inside it.
        let alone = view == .video ? focus.flatMap(edit.span(named:)) : nil
        let start = alone.map { ($0.start..<$0.until).contains(found) ? found : $0.start } ?? found
        let layered = view == .video
        reel = next
        scene = layered ? VideoScene.make(edit: edit, reel: next, withLayers: true) : nil
        videoLength = (scene ?? VideoScene.make(edit: edit, reel: .video(edit), withLayers: true)).duration
        layerLanes = (VideoTimelineNSView.bars(scene, edit).map(\.lane).max() ?? -1) + 1
        problem = nil
        generation += 1
        let mine = generation
        let wasPlaying = player.timeControlStatus != .paused
        moved(to: start)
        Task {
            do {
                let (item, made) = try await VideoPreview.item(edit: edit, reel: next, withLayers: layered)
                guard mine == generation else { return }
                build = made
                player.replaceCurrentItem(with: item)
                applyFocus()
                await player.seek(to: CMTime(seconds: start, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
                if wasPlaying { player.play() }
            } catch {
                guard mine == generation else { return }
                player.replaceCurrentItem(with: nil)
                build = nil
                problem = error.localizedDescription
            }
        }
        for (src, path) in edit.sources { if let d = index[src]?.duration { thumbnails.load(path: edit.resolve(path), duration: d) } }
    }

    private func loadIndex() {
        guard let project, let data = FileManager.default.contents(atPath: "\(VideoHome.projectPath(project))/sources.json"),
              let read = try? JSONDecoder().decode([String: VideoSourceIndex].self, from: data) else { return }
        index = read
        guard let edit else { return }
        for (src, path) in edit.sources { if let d = read[src]?.duration { thumbnails.load(path: edit.resolve(path), duration: d) } }
        if view == .footage {
            // The sources' full lengths are known only now.
            let piece = reel.piece(at: time)
            rebuild(keeping: piece.map { ($0.src, $0.sourceTime(time)) })
        }
    }

    /// Sound and words of new sources, made by the workspace's own tool.
    private func makeIndex() {
        guard let project, !indexing else { return }
        indexing = true
        Task {
            _ = await Self.runTool("index", project)
            indexing = false
        }
    }

    // MARK: Playing

    private func moved(to t: Double) {
        guard t.isFinite else { return }
        time = t
        for tell in onTime.values { tell(t) }
        let piece = shownPiece(at: t)
        if piece != current { current = piece }
    }

    /// The main piece at `t`, and with a scene shown alone its own: where the
    /// scene comes in over the one before, the reel's answer is the outgoing
    /// clip of the scene before (2026-12-18: the prompt said "scene intro"
    /// at signup's first frame).
    private func shownPiece(at t: Double) -> VideoReel.Piece? {
        let piece = reel.piece(at: t)
        guard let span = focusSpan, let piece, let clip = piece.clip, !span.clips.contains(clip - 1),
              let next = reel.pieces.first(where: { $0.clip.map { span.clips.contains($0 - 1) } ?? false && $0.at <= t + 0.001 })
        else { return piece }
        return next
    }

    func togglePlay() {
        guard player.currentItem != nil else { return }
        if isPlaying { player.pause(); return }
        if let span = focusSpan {
            if time >= span.until - 0.05 { seek(span.start) }
        } else if time >= duration - 0.05 { seek(0) }
        player.play()
    }

    func seek(_ t: Double) {
        let low = focusSpan?.start ?? 0, high = focusSpan?.until ?? duration
        let t = min(max(low, t), max(low, high - 0.02))
        moved(to: t)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(cut direction: Int) {
        let cuts = reel.pieces.map(\.at).filter { at in focusSpan.map { $0.start <= at && at < $0.until } ?? true }
        // Playing, "back" needs a moment's slack or it lands on the same cut;
        // paused, that slack would jump over the shortest clips.
        let slack = isPlaying ? 0.6 : 0.05
        let target = direction > 0 ? cuts.first { $0 > time + 0.05 } : cuts.last { $0 < time - slack }
        // A hair inside the clip: on the edge itself the player reports the one before.
        seek(target.map { $0 + 0.005 } ?? (direction > 0 ? (focusSpan?.until ?? duration) : (focusSpan?.start ?? 0)))
    }

    // MARK: One scene alone

    /// Show one scene alone (nil: the whole video): the player stops at its
    /// end, the timeline shows only it, Versions are its file's.
    func setFocus(_ name: String?) {
        guard name != focus, let edit else { return }
        if let name, edit.span(named: name) == nil { return }
        focus = name
        if view != .video { setView(.video) }
        zoom = 1
        applyFocus()
        if let span = focusSpan, !(span.start..<span.until).contains(time) { seek(span.start) }
        shownVersion = nil
        loadVersions()
    }

    /// The player stops at the shown scene's end (where the next one comes in).
    private func applyFocus() {
        guard let item = player.currentItem else { return }
        item.forwardPlaybackEndTime = focusSpan.map { CMTime(seconds: $0.until, preferredTimescale: 60_000) } ?? .invalid
    }

    /// Types into the agent's prompt, unsent (set by the screen).
    var tell: ((String) -> Void)?

    /// Point the agent at something: its reference at the prompt's cursor.
    func tell(_ reference: VideoReference) {
        guard let edit else { return }
        let text = reference.text(edit: edit, scene: scene, version: shownVersion?.id)
        if !text.isEmpty { tell?(text) }
    }

    /// "At 0:54.8 (clip 19, b at 58.8 s): ", for the agent's prompt.
    var pointer: String? {
        guard let piece = shownPiece(at: time), let project else { return nil }
        let source = "\(piece.src) at \(String(format: "%.1f", piece.sourceTime(time))) s"
        let version = shownVersion.map { ", in the earlier version \($0.id)" } ?? ""
        if view == .footage, !piece.kept { return "In \(project), at the part that was cut (\(source)\(version)): " }
        let videoTime = view == .video ? time : VideoReel.video(edit!).time(of: piece.sourceTime(time), in: piece.src)
        let t = videoTime.map { VideoClock.text($0) } ?? ""
        // With scenes: the scene, the moment in it, and the clip's number there (as the agent finds it in the files).
        if let edit, edit.hasScenes, let clip = piece.clip, let (span, n) = edit.scene(ofClip: clip - 1) {
            let inScene = videoTime.map { " at \(VideoClock.text(max(0, $0 - span.start)))" } ?? ""
            return "In \(project), at \(t) (scene “\(span.name)”\(inScene), clip \(n) of it, \(source)\(version)): "
        }
        return "In \(project), at \(t) (clip \(piece.clip ?? 0), \(source)\(version)): "
    }

    // MARK: Versions (the workspace's git history of the edit)

    /// The files a version is made of: the scene's own when one is shown
    /// alone, else the edit and every scene's.
    private func versionPaths(_ project: String) -> [String] {
        if let focus { return ["projects/\(project)/scenes/\(focus).json"] }
        return ["projects/\(project)/edit.json", "projects/\(project)/scenes"]
    }

    private func loadVersions() {
        guard let project else { return }
        let paths = versionPaths(project), focus = focus
        Task {
            let log = await Task.detached {
                Worktrees.runGit(args: ["log", "-40", "--format=%h%x09%ad%x09%s", "--date=format:%d %b, %H:%M", "--"] + paths, cwd: VideoHome.path).stdout
            }.value
            guard project == self.project, focus == self.focus else { return }
            versions = log.split(separator: "\n").compactMap { line in
                let p = line.split(separator: "\t", maxSplits: 2).map(String.init)
                return p.count == 3 ? Version(id: p[0], title: p[2], when: p[1]) : nil
            }
        }
    }

    func show(_ version: Version?) {
        guard version != shownVersion, let project else { return }
        guard let version else { shownVersion = nil; loadEdit(); return }
        let focus = focus
        Task {
            guard let (data, scenes) = await Self.read(version, project, scene: focus),
                  let old = try? Self.decode(data, project, scene: { scenes[$0] ?? Self.onDisk(project)($0) }),
                  project == self.project else { problem = "That version can't be read."; return }
            shownVersion = version
            show(old)
        }
    }

    /// Make the version on screen the video again. The present one is
    /// committed first, so nothing is lost.
    func restoreShownVersion() {
        guard let version = shownVersion, let project else { return }
        let focus = focus, paths = versionPaths(project)
        Task {
            guard let (data, scenes) = await Self.read(version, project, scene: focus) else { problem = "That version can't be read."; return }
            // A scene shown alone goes back alone; the whole video, with every scene it had then.
            var files = scenes.map { ("projects/\(project)/\($0.key)", $0.value) }
            if focus == nil { files.append(("projects/\(project)/edit.json", data)) }
            let what = focus.map { "\($0): " } ?? ""
            let failed = await Task.detached { () -> Bool in
                func commit(_ message: String) {
                    // git refuses the whole command over a path that isn't there (a video without scenes has no folder).
                    let here = paths.filter { FileManager.default.fileExists(atPath: "\(VideoHome.path)/\($0)") }
                    guard !here.isEmpty else { return }
                    _ = Worktrees.runGit(args: ["add", "-A", "--"] + here, cwd: VideoHome.path)
                    _ = Worktrees.runGit(args: ["commit", "-m", message, "--"] + here, cwd: VideoHome.path)
                }
                commit("\(what)before going back to \(version.id)")
                do {
                    for (file, bytes) in files {
                        let url = URL(fileURLWithPath: "\(VideoHome.path)/\(file)")
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try bytes.write(to: url, options: .atomic)
                    }
                } catch { return true }
                commit("\(what)back to: \(version.title)")
                return false
            }.value
            if failed { problem = "Could not write the edit file."; return }
            shownVersion = nil
            loadEdit()
            loadVersions()
        }
    }

    /// A version's `edit.json` and its scenes' files then (by their path from the
    /// video's folder). `scene`: only that scene's, with the edit as it is now.
    private static func read(_ version: Version, _ project: String, scene: String?) async -> (Data, [String: Data])? {
        await Task.detached { () -> (Data, [String: Data])? in
            func show(_ path: String) -> Data? {
                let r = Worktrees.runGit(args: ["show", "\(version.id):projects/\(project)/\(path)"], cwd: VideoHome.path)
                return r.exit == 0 ? Data(r.stdout.utf8) : nil
            }
            if let scene {
                guard let now = FileManager.default.contents(atPath: VideoHome.editPath(project)),
                      let then = show("scenes/\(scene).json") else { return nil }
                return (now, ["scenes/\(scene).json": then])
            }
            guard let edit = show("edit.json") else { return nil }
            var scenes: [String: Data] = [:]
            let names = (try? JSONDecoder().decode(SceneList.self, from: edit))?.scenes ?? []
            for name in names where VideoEdit.isSceneName(name) { scenes["scenes/\(name).json"] = show("scenes/\(name).json") }
            return (edit, scenes)
        }.value
    }

    private struct SceneList: Decodable { let scenes: [String]? }

    // MARK: The final file

    private func updateFinalFile() {
        guard let project else { return }
        if making.contains(project) { finalFile = .making; return }
        guard let made = VideoHome.modified(VideoHome.finalPath(project)) else { finalFile = .none; return }
        let edited = VideoHome.editModified(project) ?? .distantPast
        finalFile = made > edited ? .ready : .outdated
    }

    func makeFinalFile() {
        guard let project, !project.isEmpty, making.insert(project).inserted else { return }
        updateFinalFile()
        Task {
            let failure = await Self.runTool("render", project)
            making.remove(project)
            updateFinalFile()
            if let failure, project == self.project { finalFile = .failed(failure) }
        }
    }

    /// Runs one of the workspace's tools; nil when it worked, else what it said.
    private static func runTool(_ tool: String, _ project: String) async -> String? {
        await Task.detached { () -> String? in
            // As in the agent's terminal: this app's orc (the engine, the
            // words) and its helpers (ffmpeg, uv) — never another install's.
            var env = ProcessInfo.processInfo.environment
            var path = Shell.loginShellPATH() ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            if let orc = Shell.orcBinaryPath() {
                env["ORCHESTRATOR_BIN"] = orc
                path = "\((orc as NSString).deletingLastPathComponent):\(path)"
            }
            if let helpers = BundledHelpers.directory { path += ":\(helpers)" }
            env["PATH"] = path
            do {
                let r = try await LoggedProcess.run("\(VideoHome.path)/tools/\(tool)", [project], environment: env, cwd: VideoHome.path,
                                                    log: "\(VideoHome.path)/cache/\(tool).log", timeout: 3600)
                return r.status == 0 ? nil : (r.logTail.split(separator: "\n").last.map(String.init) ?? "It stopped without a message.")
            } catch { return "\(error)" }
        }.value
    }
}

/// The terminal store, for the one thing the model asks of it (the agent of a
/// new video becomes that video's). Set by the screen.
@MainActor enum TerminalStoreLink { static weak var store: TerminalStore? }
