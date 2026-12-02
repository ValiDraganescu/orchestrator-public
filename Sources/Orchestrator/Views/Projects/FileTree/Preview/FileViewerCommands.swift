import SwiftUI
import OrchestratorCore

/// What the open file viewer offers the View menu. Published by `FileViewer`
/// as a focused scene value, so the menu acts on the window's open file.
struct FileViewerActions {
    var canWrap: Bool
    var wraps: Bool
    var toggleWrap: () -> Void
    /// Markdown, SVG, CSV and JSON: the three view modes.
    var hasModes: Bool
    var mode: FileViewMode
    /// "Editor" or "Source".
    var textName: String
    var setMode: (FileViewMode) -> Void
    /// JSON: re-print it indented, or without whitespace.
    var canFormat: Bool
    var format: () -> Void
    var minify: () -> Void
    /// The file's diff since the last commit (`Diff/`).
    var hasChanges: Bool
    var showsChanges: Bool
    var toggleChanges: () -> Void
}

extension FocusedValues {
    @Entry var fileViewer: FileViewerActions?
}

/// View menu: Show Changes (⌥⌘C), Soft Wrap (⌥⌘Z), the view modes
/// (⌃⌘1/2/3) and Format JSON (⌥⌘L, JetBrains' Reformat Code). Each needs ⌘ plus ⌥ or ⌃: the terminal keeps plain-⌥ keys and
/// forwards plain-⌘ ones to its program, but leaves these to the menu.
struct FileViewerMenuItems: View {
    @FocusedValue(\.fileViewer) private var viewer

    var body: some View {
        Toggle("Show Changes", isOn: Binding(get: { viewer?.showsChanges ?? false }, set: { _ in viewer?.toggleChanges() }))
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(!(viewer?.hasChanges ?? false))
        Toggle("Soft Wrap", isOn: Binding(get: { viewer?.wraps ?? false }, set: { _ in viewer?.toggleWrap() }))
            .keyboardShortcut("z", modifiers: [.command, .option])
            .disabled(!(viewer?.canWrap ?? false))
        modeItem(.editor, "\(textName) Only", key: "1")
        modeItem(.split, "\(textName) and Preview", key: "2")
        modeItem(.preview, "Preview Only", key: "3")
        Button("Format JSON") { viewer?.format() }
            .keyboardShortcut("l", modifiers: [.command, .option])
            .disabled(!(viewer?.canFormat ?? false))
        Button("Minify JSON") { viewer?.minify() }
            .disabled(!(viewer?.canFormat ?? false))
    }

    private var textName: String { viewer?.textName ?? "Editor" }

    private func modeItem(_ mode: FileViewMode, _ title: String, key: Character) -> some View {
        Toggle(title, isOn: Binding(get: { viewer?.hasModes == true && viewer?.mode == mode }, set: { _ in viewer?.setMode(mode) }))
            .keyboardShortcut(KeyEquivalent(key), modifiers: [.command, .control])
            .disabled(!(viewer?.hasModes ?? false))
    }
}
