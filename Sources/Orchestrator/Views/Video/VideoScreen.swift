import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The Video tab: the workspace's files on the left (shown on demand), the
/// video and its timeline, and on the right the agent that does the editing. The user talks and watches; the panel shows
/// the edit and never changes it.
struct VideoScreen: View {
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var state: AppState
    @ObservedObject private var studio = VideoStudio.shared
    @AppStorage("videoAgentWidth") private var agentWidth = 440.0
    @AppStorage("videoAgentVisible") private var agentVisible = true
    @AppStorage("videoFilesVisible") private var filesVisible = false
    @State private var width: CGFloat = 0

    private static let minAgent: CGFloat = 300, minStage: CGFloat = 520, filesWidth: CGFloat = 250
    /// What a narrow window squeezes the side panes down to, and the least
    /// the video keeps (its transport row): the tab fits 900pt with both open.
    private static let leastFiles: CGFloat = 170, leastAgent: CGFloat = 250, leastStage: CGFloat = 420

    var body: some View {
        // The width the window offers, measured outside the content: the
        // row's own width grows with what it holds, and measuring that never
        // squeezed the panes (the row stayed too wide and said so).
        GeometryReader { geo in
            screen
                .onChange(of: geo.size.width, initial: true) { _, offered in width = offered }
        }
    }

    private var screen: some View {
        VStack(spacing: 0) {
            VideoHeader(studio: studio, agentVisible: $agentVisible, filesVisible: $filesVisible, restart: restart)
            // Files on the left, the agent on the right, as everywhere in the app.
            HStack(spacing: 0) {
                if filesVisible {
                    FileTreeView(model: studio.files)
                        .contentSheet()
                        .frame(width: fit.files)
                        .padding(.bottom, AppShellTokens.paddingM)
                        .padding(.trailing, AppShellTokens.paddingM)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                ZStack {
                    Group {
                        if studio.project == nil {
                            VideoNoVideos(project: studio.scopeRoot?.displayTitle ?? "this project") { studio.open("") }
                        } else if studio.project?.isEmpty ?? true {
                            VideoEmptyStage()
                        } else {
                            VideoStage(studio: studio, point: point)
                        }
                    }
                    if filesVisible { VideoOpenFile(files: studio.files) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, AppShellTokens.paddingM)
                if agentVisible {
                    VideoPaneHandle(width: $agentWidth, range: Self.minAgent...max(Self.minAgent, width - Self.minStage - filesSpace))
                    agent
                        .frame(width: fit.agent)
                }
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .animation(.easeOut(duration: 0.2), value: filesVisible)
        }
        .task {
            TerminalStoreLink.store = store
            studio.tell = { [self] in point($0) }
            await studio.follow()
        }
        // The video's agent, among its project's terminals or the
        // workspace's own: a new video or a move changes the key.
        .onChange(of: studio.agentKey, initial: true) { _, _ in
            if let project = studio.project { store.openVideoAgent(for: project, in: studio.scopeRoot) }
        }
    }

    /// The side panes' widths: the agent as dragged (kept clear of the
    /// video's 520pt when there's room), then both squeezed toward their
    /// least when the window is narrow (`PaneFit`).
    private var fit: (files: CGFloat, agent: CGFloat) {
        let gap = AppShellTokens.paddingM
        let files = filesVisible ? Self.filesWidth : 0
        let agent = width > 0 ? min(agentWidth, max(Self.minAgent, width - Self.minStage - filesSpace)) : agentWidth
        let room = width - 2 * gap - Self.leastStage - (filesVisible ? gap : 0) - (agentVisible ? gap : 0)
        let fitted = PaneFit.squeeze([files, agentVisible ? agent : 0],
                                     minimums: [filesVisible ? Self.leastFiles : 0, agentVisible ? Self.leastAgent : 0], into: room)
        return (fitted[0], fitted[1])
    }

    private var filesSpace: CGFloat { filesVisible ? Self.filesWidth + AppShellTokens.paddingM : 0 }



    @ViewBuilder private var agent: some View {
        if studio.project == nil {
            // No video open (a project with none yet): no agent until New Video.
            Color.clear
        } else if let root = studio.scopeRoot ?? store.videoRoot {
            VideoAgentPane(root: root, project: studio.project ?? "", scope: studio.scopeRoot, isVisible: state.currentTab == .video)
        } else {
            Color.clear
        }
    }

    private func restart() {
        if let project = studio.project { store.restartVideoAgent(for: project, in: studio.scopeRoot) }
    }

    /// Put a moment into the agent's prompt, unsent, with the keyboard there.
    private func point(_ text: String) {
        guard let project = studio.project else { return }
        agentVisible = true
        let session = store.openVideoAgent(for: project, in: studio.scopeRoot)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard let view = session.view else { return }
            view.feedInput(text, submit: false)
            view.window?.makeFirstResponder(view)
        }
    }
}

/// A file opened from the tree, over the video; the player stays underneath,
/// paused where it was. Its own view: it observes the tree, which the screen
/// doesn't, so a click on a row shows the file.
private struct VideoOpenFile: View {
    @ObservedObject var files: FileTreeModel

    var body: some View {
        if let open = files.selectedPath, Self.isFile(open) {
            FileViewer(path: open, navigation: files.codeNavigation, intelligence: files.codeIntelligence) {
                files.selectedPath = nil
            }
            .contentSheet()
            .environment(\.followAudioTrack) { [files] from, to in
                if files.selectedPath == from { files.selectedPath = to }
            }
        }
    }

    private static func isFile(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && !dir.boolValue
    }
}

/// The agent's terminal, on the same sheet as everywhere else. `root` is
/// where the agent lives (the video's project, or the workspace's own
/// root), observed so a started or closed agent shows.
private struct VideoAgentPane: View {
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject var root: RootProject
    let project: String
    let scope: RootProject?
    let isVisible: Bool

    var body: some View {
        if let session = store.videoAgent(for: project, in: scope) {
            VideoAgentTerminal(session: session, isVisible: isVisible)
        } else {
            VStack(spacing: AppShellTokens.paddingM) {
                Text("The agent for this video is closed.")
                    .scaledFont(.callout)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Button("Start an Agent") { store.openVideoAgent(for: project, in: scope) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Observes the session: its view exists only once the resume ran.
private struct VideoAgentTerminal: View {
    @ObservedObject var session: TerminalSession
    let isVisible: Bool

    var body: some View {
        UnderFloatingBars(.bottom) { bars in
            TerminalContainer(session: session, isVisible: isVisible)
                .terminalSheet(clearing: bars)
        }
        .padding(.bottom, AppShellTokens.paddingM)
    }
}

/// A project with no videos yet: one button starts the first, and its agent.
private struct VideoNoVideos: View {
    let project: String
    let start: () -> Void

    var body: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "film.stack")
                .scaledFont(.system(size: 28))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text("No videos for \(project) yet")
                .scaledFont(.title3)
            Text("A video for a project has an agent among its terminals: it reads the project's docs, knowledge, features and artifacts, and can ask its agents.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Button("New Video", action: start)
                .buttonStyle(.glassProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentSheet()
    }
}

/// Nothing to show yet: what to do, in one line.
private struct VideoEmptyStage: View {
    var body: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "film")
                .scaledFont(.system(size: 28))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text("Tell the agent what the video is about")
                .scaledFont(.title3)
            Text("Drop recordings, sound or pictures on the agent. The video appears here as soon as it has a first cut.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentSheet()
    }
}

/// The gap between the video and the agent, dragged to resize the agent
/// (it grows to the left).
private struct VideoPaneHandle: View {
    @Binding var width: Double
    let range: ClosedRange<CGFloat>
    @State private var anchor: (x: CGFloat, width: Double)?

    var body: some View {
        Color.clear
            .frame(width: AppShellTokens.paddingM)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { drag in
                    let from = anchor ?? (drag.startLocation.x, min(max(width, range.lowerBound), range.upperBound))
                    anchor = from
                    width = min(max(from.width - (drag.location.x - from.x), range.lowerBound), range.upperBound)
                }
                .onEnded { _ in anchor = nil })
    }
}
