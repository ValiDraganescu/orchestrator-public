import AppKit
import Carbon.HIToolbox
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The Assistant tab: persistent Claude sessions homed in
/// `AssistantHome.path()` (one or more instances, tabs in the header),
/// full-bleed terminal over the shared bottom tab strip (Servers shape —
/// no sidebar).
///
/// Lifecycle: the first instance is created lazily on first visit
/// (`ensureAssistantSession` — provisions the home dir, seeds CLAUDE.md,
/// runs ProjectInitializer) and the selected one is resumed on tab
/// activation via `assistantSession()` (render-safe deferred resume, same
/// chokepoint pattern as `TerminalStore.selectedSession()`). All mutations
/// happen in activation handlers, never in `body` (CLAUDE.md "Render-cycle
/// safety").
struct AssistantScreen: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var store: TerminalStore

    /// Voice pipeline, owned here (not in the bar) so the orb overlay and
    /// the app-wide Option+Space toggle share the same instance.
    @ObservedObject private var voice = AssistantVoiceController.shared

    /// System-wide Option+Space (Carbon hotkey — fires in any app, swallows
    /// the key). Installed once; this view stays mounted for the app's
    /// lifetime via the tab ZStack.
    @State private var hotkey: GlobalHotkey?

    /// File explorer over the assistant's home. Owned here, not by the
    /// pane: the pane is unmounted while the tab is hidden (`WhileShown`),
    /// and the open file and expanded folders must survive that.
    @StateObject private var fileTree = FileTreeModel(rootPath: AssistantHome.path())

    var body: some View {
        // The pane only while the tab shows; the hotkey, voice and session
        // here stay mounted on every tab.
        WhileShown {
            VStack(spacing: 0) {
                if let root = store.assistantRoot {
                    AssistantInstances(root: root, voice: voice, isVisible: state.currentTab == .assistant, fileTree: fileTree)
                } else {
                    placeholder
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            activateIfCurrent()
            installHotkey()
            VoiceHUD.shared.start()
        }
        .onDisappear { hotkey = nil }
        .onChange(of: state.currentTab) { _, tab in
            if tab == .assistant { activate() }
        }
    }

    /// Option+Space toggles dictation from ANYWHERE — any app, any
    /// Orchestrator tab. First press starts listening, second press stops
    /// and delivers. Where the text goes is decided at press time:
    /// Assistant tab visible → typed into the assistant + submitted;
    /// Orchestrator frontmost elsewhere → pasted into the focused input;
    /// another app frontmost → ⌘V there (Accessibility) — and it's always
    /// on the clipboard regardless, so nothing is ever lost.
    private func installHotkey() {
        guard hotkey == nil else { return }
        hotkey = GlobalHotkey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), id: 1) {
            // Dictation switched off (Settings ▸ Features): the key does nothing.
            guard FeatureSettings.isOn(.dictation) else { return }
            // A note-taking session owns the mic until ⇧⌥Space ends it.
            if voice.isTakingNotes {
                NSSound.beep()
                return
            }
            let wasActive = NSApp.isActive
            let target: AssistantVoiceController.DeliveryTarget
            if !wasActive {
                target = .otherApp
            } else if state.currentTab == .assistant {
                activate()
                target = store.assistantSession().map { .assistantSession($0) } ?? .focusedInput(projectRoot: nil)
            } else {
                // The selected terminal's project scopes the vocabulary.
                let root = store.selectedID.flatMap { store.rootContaining($0) }?.cwd
                target = .focusedInput(projectRoot: root)
            }
            let starting = !voice.isListening
            voice.toggle(target: target)
            // No orb visible when another app is frontmost — give an
            // audible cue that dictation armed / disarmed.
            if !wasActive { NSSound(named: starting ? "Pop" : "Tink")?.play() }
        }
        if hotkey == nil { Log.info("AssistantScreen: Option+Space hotkey registration failed") }
    }

    /// The ZStack keeps this view mounted on every tab — only do work
    /// when the Assistant tab is actually the active one.
    private func activateIfCurrent() {
        if state.currentTab == .assistant { activate() }
    }

    /// Event-path (never render-path) activation: create the session on
    /// first visit, schedule its resume, and publish it to `body`.
    private func activate() {
        store.ensureAssistantSession()
        _ = store.assistantSession() // schedules deferred wireAndResume
        OrbPipeline.warmUp() // compile the orb shader before the first mic tap
        TranscriptCleaner.warmUp() // load the on-device LLM before the first dictation
    }

    private var placeholder: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "sparkles")
                .scaledFont(.system(size: 28, weight: .regular))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text("Starting your assistant…")
                .scaledFont(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The selected instance's pane, or an empty state once the last one is
/// closed. Observes the root so "+", close, `exit` and `/rename` re-render;
/// a removed instance hands the screen to its neighbour, resumed here (an
/// event path, never `body`).
private struct AssistantInstances: View {
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject var root: RootProject
    @ObservedObject var voice: AssistantVoiceController
    let isVisible: Bool
    @ObservedObject var fileTree: FileTreeModel

    var body: some View {
        Group {
            if let session = store.selectedAssistant {
                AssistantTerminalPane(session: session, root: root, voice: voice, isVisible: isVisible, fileTree: fileTree)
            } else {
                VStack(spacing: AppShellTokens.paddingM) {
                    Image(systemName: "sparkles")
                        .scaledFont(.system(size: 28, weight: .regular))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Text("No assistant open")
                        .scaledFont(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Button("New Assistant") { AssistantInstanceTabs.show(store.newAssistantSession(), store: store) }
                        .buttonStyle(.glass)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: root.children.map(\.id)) { _, _ in
            if isVisible { _ = store.assistantSession() }
        }
    }
}

/// Terminal + voice bar for the assistant session. Separate child view so
/// `@ObservedObject` re-renders when the deferred resume flips `isRunning`
/// and populates `view` (same pattern as `TerminalDetail`).
private struct AssistantTerminalPane: View {
    @EnvironmentObject private var store: TerminalStore
    @ObservedObject var session: TerminalSession
    let root: RootProject
    @ObservedObject var voice: AssistantVoiceController
    /// The Assistant screen stays mounted on every tab; drops must only
    /// land here while it's the visible one.
    let isVisible: Bool

    /// File explorer over the assistant's home (CLAUDE.md persona,
    /// memory/, skills, …) — same `FileTreeView` + `FileViewer` the
    /// project sidebar uses; an open file covers the terminal. Toggle persisted across launches.
    @ObservedObject var fileTree: FileTreeModel
    @AppStorage("assistantFilesVisible") private var filesVisible = false
    /// Reminders + their planned phone alarms, on the right.
    @AppStorage("assistantAlertsVisible") private var alertsVisible = false

    var body: some View {
        VStack(spacing: 0) {
            header
            // Each column is content on its own rounded sheet under the
            // glass header: files, the terminal (or an open file), alerts.
            HStack(spacing: AppShellTokens.paddingM) {
                if filesVisible {
                    FileTreeView(model: fileTree)
                        .contentSheet()
                        .frame(width: 260)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                // An open file covers the terminal entirely (the terminal
                // stays mounted underneath, so its PTY view never moves).
                // The terminal's sheet runs under the floating dock; the
                // terminal (and an open file over it) stays clear of it.
                UnderFloatingBars(.bottom) { bars in
                    ZStack {
                        TerminalContainer(session: session, isVisible: isVisible)
                            .terminalSheet(clearing: bars)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let openPath = fileTree.selectedPath, Self.isFile(openPath) {
                            FileViewer(path: openPath, navigation: fileTree.codeNavigation, intelligence: fileTree.codeIntelligence) { fileTree.selectedPath = nil }
                                .contentSheet()
                                .padding(.bottom, bars.bottom)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .environment(\.followAudioTrack) { [fileTree] from, to in
                                    if fileTree.selectedPath == from { fileTree.selectedPath = to }
                                }
                        }
                    }
                }
                if alertsVisible {
                    UpcomingAlertsPane()
                        .contentSheet()
                        .frame(width: 280)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: filesVisible)
            .animation(.easeOut(duration: 0.2), value: alertsVisible)
            .padding([.horizontal, .bottom], AppShellTokens.paddingM)
        }
    }

    private static func isFile(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && !dir.boolValue
    }

    private var filesToggle: some View {
        Button {
            filesVisible.toggle()
            if !filesVisible { fileTree.selectedPath = nil }
        } label: {
            Label("Files", systemImage: filesVisible ? "sidebar.left" : "sidebar.leading")
                .scaledFont(.system(size: 11))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .segmentHighlight(isSelected: filesVisible)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(filesVisible ? .primary : .secondary)
        .help("Browse the assistant's home folder — CLAUDE.md persona, memory, skills")
    }

    private var alertsToggle: some View {
        Button { alertsVisible.toggle() } label: {
            Label("Alerts", systemImage: alertsVisible ? "bell.fill" : "bell")
                .scaledFont(.system(size: 11))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .segmentHighlight(isSelected: alertsVisible)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(alertsVisible ? .primary : .secondary)
        .help("Reminders and their planned phone alarms")
    }

    /// No bar of its own (Liquid Glass): Files | Alerts are one glass
    /// capsule with the open ones lifted, the mic a glass circle, Open in…
    /// a glass button, all in one container.
    private var header: some View {
        GlassBarRow(spacing: AppShellTokens.paddingM) {
            Image(systemName: "sparkles")
                .scaledFont(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text("Assistant")
                .scaledFont(.system(size: 13, weight: .semibold))
            AssistantInstanceTabs(root: root)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                filesToggle
                alertsToggle
            }
            .padding(3)
            .glassCapsule()
            AssistantVoiceControls(session: session, voice: voice)
                .help("Dictate (⌥Space / ⇧⌘M) — feedback appears in the floating bubble")
            openInMenu
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
    }

    /// Open the assistant's home folder (its CLAUDE.md persona, memory/,
    /// skills, git history) in an external app — same options the project
    /// file tree offers.
    private var openInMenu: some View {
        let home = URL(fileURLWithPath: AssistantHome.path())
        return Menu {
            Button("Edit CLAUDE.md (persona)") {
                NSWorkspace.shared.open(home.appendingPathComponent("CLAUDE.md"))
            }
            Divider()
            Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([home]) }
            Button("VS Code") { open(home, bundleID: "com.microsoft.VSCode") }
            Button("Xcode") { open(home, bundleID: "com.apple.dt.Xcode") }
            ForEach(jetBrainsIDEs, id: \.url) { ide in
                Button(ide.name) {
                    NSWorkspace.shared.open([home], withApplicationAt: ide.url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                }
            }
            Button("Default App") { NSWorkspace.shared.open(home) }
            if let assistant = store.assistantRoot {
                Divider()
                ClaudeProfileMenu(root: assistant)
                GrokProfileMenu(root: assistant)
            }
            Divider()
            Button("Copy Path") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(home.path, forType: .string)
            }
        } label: {
            Label("Open in…", systemImage: "arrow.up.forward.app")
                .scaledFont(.system(size: 11))
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .help("Open the assistant's home folder — its CLAUDE.md persona, memory and skills")
    }

    /// Installed JetBrains IDEs (incl. Toolbox installs under
    /// ~/Applications and Android Studio), discovered by bundle id so new
    /// products / renames show up without a code change. Filesystem scan,
    /// but only of a few dozen app bundles — cheap enough for a menu build.
    private var jetBrainsIDEs: [(name: String, url: URL)] {
        let dirs = ["/Applications", NSHomeDirectory() + "/Applications",
                    NSHomeDirectory() + "/Applications/JetBrains Toolbox"]
        var found: [(String, URL)] = []
        for dir in dirs {
            guard let apps = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for app in apps where app.hasSuffix(".app") {
                let url = URL(fileURLWithPath: dir).appendingPathComponent(app)
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
                let isJetBrains = id.hasPrefix("com.jetbrains.") && id != "com.jetbrains.toolbox"
                guard isJetBrains || id.hasPrefix("com.google.android.studio") else { continue }
                found.append((String(app.dropLast(4)), url))
            }
        }
        return found.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    private func open(_ url: URL, bundleID: String) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSWorkspace.shared.open(url)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }
}
