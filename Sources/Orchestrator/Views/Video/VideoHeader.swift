import AppKit
import OrchestratorCore
import OrchestratorVideo
import OrchestratorUI
import SwiftUI

/// Which video, what it is now, and what you can look at: the video or the
/// whole footage, earlier versions, the final file.
struct VideoHeader: View {
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var state: AppState
    @ObservedObject var studio: VideoStudio
    @Binding var agentVisible: Bool
    @Binding var filesVisible: Bool
    let restart: () -> Void

    var body: some View {
        GlassBarRow(spacing: AppShellTokens.paddingM) {
            filesToggle
            VideoProjectMenu(studio: studio)
            picker
            // The first to give way when the row is narrow: the whole
            // summary, then the length alone, then nothing.
            if let edit = studio.edit { summary(edit).layoutPriority(-1) }
            Spacer(minLength: 0)
            if studio.edit != nil {
                HStack(spacing: 2) {
                    segment("Video", .video, "The video as it is now")
                    segment("Footage", .footage, "Everything that was recorded, with the parts that were cut marked")
                }
                .padding(3)
                .glassCapsule()
                .fixedSize()
                versions
                finalFile
            }
            agentToggle
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    private var picker: some View {
        Menu {
            ForEach(studio.projects, id: \.self) { name in
                Toggle(name, isOn: Binding(get: { studio.project == name }, set: { _ in studio.open(name) }))
            }
            if !studio.projects.isEmpty { Divider() }
            Button("New Video") { studio.open("") }
            if let video = studio.project, !video.isEmpty { moveMenu(video) }
            Divider()
            Button("New Conversation with the Agent", action: restart)
            if let root = studio.scopeRoot, let video = studio.project, let agent = store.videoAgent(for: video, in: root) {
                Button("Show the Agent in Projects") {
                    state.selectRoot(root.id, store: store)
                    state.selectTerminalSession(agent.id)
                    state.currentTab = .projects
                }
            }
            // A project's videos run on the project's own Claude profile.
            if studio.scopeRoot == nil, let root = store.videoRoot { ClaudeProfileMenu(root: root) }
            Button("Show Files in Finder") {
                let path = studio.project.map { $0.isEmpty ? VideoHome.path : VideoHome.projectPath($0) } ?? VideoHome.path
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        } label: {
            Text(studio.edit?.title ?? (studio.project == nil ? "No Videos" : studio.project!.isEmpty ? "New Video" : studio.project!))
                .scaledFont(.system(size: 13, weight: .semibold))
                .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .help(studio.scopeRoot.map { "Videos for \($0.displayTitle)" } ?? "Videos for no project")
    }

    /// The video is for another project (or none): its agent goes there with it.
    private func moveMenu(_ video: String) -> some View {
        let current = studio.root(of: video)
        return Menu("Move to Project") {
            Button("No Project") { studio.move(to: nil) }
                .disabled(current == nil)
            Divider()
            ForEach(store.orderedRoots) { root in
                Button(root.displayTitle) { studio.move(to: root) }
                    .disabled(root.id == current?.id)
            }
        }
    }

    private func summary(_ edit: VideoEdit) -> some View {
        let used = Set(edit.clips.map(\.src)), footage = used.compactMap { studio.index[$0]?.duration }.reduce(0, +)
        let length = VideoClock.text(studio.videoLength, tenths: false)
        let full = footage > 0 ? "\(length), cut from \(VideoClock.text(footage, tenths: false))" : length
        return ViewThatFits(in: .horizontal) {
            Text(full).fixedSize()
            Text(length).fixedSize()
            Color.clear.frame(width: 0, height: 0)
        }
        .scaledFont(.callout.monospacedDigit())
        .foregroundStyle(AppShellTokens.secondaryInk)
        .help(full)
    }

    private func segment(_ title: String, _ view: VideoStudio.View, _ help: String) -> some View {
        Button { studio.setView(view) } label: {
            Text(title)
                .scaledFont(.system(size: 11))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .segmentHighlight(isSelected: studio.view == view)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(studio.view == view ? AppShellTokens.selectedInk : .primary)
        .accessibilityAddTraits(studio.view == view ? [.isSelected] : [])
        .help(help)
    }

    private var versions: some View {
        Menu {
            // A scene shown alone has its own versions: going back to one changes only that scene.
            if let focus = studio.focus { Text("The scene “\(focus)”") }
            Toggle("Now", isOn: Binding(get: { studio.shownVersion == nil }, set: { _ in studio.show(nil) }))
            if !studio.versions.isEmpty { Divider() }
            ForEach(studio.versions) { version in
                Toggle(isOn: Binding(get: { studio.shownVersion == version }, set: { _ in studio.show(version) })) {
                    Text(version.title)
                    Text(version.when)
                }
            }
        } label: {
            Label("Versions", systemImage: "clock.arrow.circlepath").scaledFont(.system(size: 11))
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .help(studio.focus.map { "Look at an earlier version of the scene “\($0)”, and go back to it (the other scenes stay as they are)" }
              ?? "Look at an earlier version, and go back to it")
    }

    @ViewBuilder private var finalFile: some View {
        switch studio.finalFile {
        case .making:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Making the file…").scaledFont(.system(size: 11))
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .glassCapsule(interactive: false)
        case .ready:
            glassButton("Show File", "checkmark.circle", "The final file is up to date with the edit. Shows it in Finder.") {
                guard let project = studio.project else { return }
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: VideoHome.finalPath(project))])
            }
        case .none, .outdated:
            glassButton("Make File", "square.and.arrow.down", studio.finalFile == .none
                ? "Makes the full-quality video file" : "The edit changed after the last file was made. Makes it again in full quality.") { studio.makeFinalFile() }
        case .failed(let reason):
            glassButton("Try Again", "exclamationmark.triangle", "The file could not be made: \(reason)") { studio.makeFinalFile() }
        }
    }

    private func glassButton(_ title: String, _ icon: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon).scaledFont(.system(size: 11)) }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .fixedSize()
            .help(help)
    }

    /// The workspace's files on the left: the video's folder with its media
    /// and renders, the tools, the skills.
    private var filesToggle: some View {
        Button {
            filesVisible.toggle()
            if !filesVisible { studio.files.selectedPath = nil }
        } label: {
            Image(systemName: "sidebar.left").scaledFont(.system(size: 12))
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help(filesVisible ? "Hide the files" : "Show the files: the video's folder, its media, the tools and the skills")
        .accessibilityLabel(filesVisible ? "Hide the files" : "Show the files")
    }

    private var agentToggle: some View {
        Button { agentVisible.toggle() } label: {
            Image(systemName: "sidebar.right").scaledFont(.system(size: 12))
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help(agentVisible ? "Hide the agent" : "Show the agent")
        .accessibilityLabel(agentVisible ? "Hide the agent" : "Show the agent")
    }
}
