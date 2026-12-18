import SwiftUI
import OrchestratorCore

/// The menu items that act on one window's navigation (tab, project,
/// panes). They target the key window's `AppState` (`@FocusedObject`,
/// published by `OrchestratorWindow`); with no Orchestrator window key
/// (Settings in front) the most recently active one.
struct WindowCommands: Commands {
    let store: TerminalStore
    @FocusedObject private var focused: AppState?
    @ObservedObject private var features = FeatureSettings.shared

    private var state: AppState? { focused ?? WindowStates.shared.active }

    var body: some Commands {
        // The current project's actions, the same list as the toolbar
        // picker's right-click menu (`ProjectActionsMenuItems`).
        CommandMenu("Project") {
            if let state {
                CurrentProjectMenuItems(state: state, store: store)
            } else {
                Button("No Project Open") {}.disabled(true)
            }
        }

        // Notes tab: the selected note's Markdown, pictures linked by
        // absolute path. Only live on that tab so ⇧⌘C stays free elsewhere.
        // JetBrains' New Scratch File: a language popup, then a scratch in
        // App Support opened in the file viewer.
        CommandGroup(after: .newItem) {
            if let state { NewScratchMenuItem(state: state) }
        }

        CommandGroup(after: .pasteboard) {
            Button("Copy Note as Markdown") { NotesLibrary.shared.copySelectedMarkdown() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(state?.currentTab != .notes)
        }

        CommandGroup(after: .toolbar) {
            if let state {
                // ⌘1…⌘9 follow the strip's order, which the user can drag;
                // a feature that is off has no tab.
                ForEach(Array(state.tabOrder.filter { features.isOn($0.feature) }.enumerated()), id: \.element) { index, tab in
                    if index < 9 {
                        Button(tab.label) { state.currentTab = tab }
                            .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    } else {
                        Button(tab.label) { state.currentTab = tab }
                    }
                }
                Divider()
                StarredProjectMenuItems(state: state, store: store)
                Divider()
                ContentPaneMenuItems(state: state)
                SearchEverywhereMenuItem(state: state)
                PromptQueueMenuItem(state: state, store: store)
                ToolWindowMenuItems(state: state, store: store)
                Divider()
            }
            FileViewerMenuItems()
            DiffFoldMenuToggle()
            Divider()
            TextScaleMenuItems()
            AppearanceMenu()
            Divider()
            SoundsMenuToggle()
            DebugModeMenuToggle()
        }
    }
}
