import AppKit
import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSyntax

/// Detail pane for the project's `.claude/prompt-extension.md`. The
/// body is appended to every Orchestrator-spawned Claude via
/// `--append-system-prompt`. Edits affect the next spawn, not the
/// running Claude. Provides with the
/// same file-backed read/write helpers.
struct SystemPromptDetailView: View {
    let projectPath: String

    @State private var content: String = ""
    @State private var mode: Mode = .preview
    @State private var saveTask: Task<Void, Never>?
    @State private var lastError: String?

    enum Mode: Hashable { case preview, edit }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            content(for: mode)
                .contentSheet()
                .padding([.horizontal, .bottom], AppShellTokens.paddingM)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: load)
        .onChange(of: projectPath) { _, _ in load() }
    }

    private var toolbar: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "text.append")
                .foregroundStyle(AppShellTokens.secondaryInk)
            Text("System Prompt Extension")
                .scaledFont(.system(size: 13, weight: .semibold))
            Text(".claude/prompt-extension.md")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
            Spacer()
            if let lastError {
                Text(lastError)
                    .foregroundStyle(.red)
                    .scaledFont(.caption)
                    .lineLimit(1)
            }
            Picker("Mode", selection: $mode) {
                Text("Preview").tag(Mode.preview)
                Text("Edit").tag(Mode.edit)
            }
            .pickerStyle(.segmented)
            .frame(width: 160)
            menu
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingS)
        // On the window's ground (no bar behind it).
    }

    @ViewBuilder
    private var menu: some View {
        Menu {
            Button("Reveal in Finder") {
                let url = URL(fileURLWithPath: PromptExtension.path(projectRoot: projectPath))
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            Divider()
            Button("Delete File", role: .destructive) { deleteFile() }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .frame(width: 30)
    }

    @ViewBuilder
    private func content(for mode: Mode) -> some View {
        switch mode {
        case .preview:
            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyState
            } else {
                MarkdownWebView(html: MarkdownRenderer.render(content))
            }
        case .edit:
            TextEditor(text: $content)
                .scaledFont(.system(size: 13).monospaced())
                .padding(AppShellTokens.paddingS)
                .background(Color(nsColor: SyntaxTheme.background), in: Rectangle())
                .foregroundStyle(Color(nsColor: SyntaxTheme.text))
                .scrollContentBackground(.hidden)
                .onChange(of: content) { _, newValue in
                    scheduleSave(newValue)
                }
        }
    }

    private var emptyState: some View {
        EmptyState(
            icon: "text.append",
            iconSize: 36,
            iconColor: Color.secondary.opacity(0.5),
            title: "No system prompt extension yet",
            message: "Switch to Edit and write Markdown — its contents are appended to the system prompt of every Claude Code terminal spawned in this project, via `--append-system-prompt`."
        )
    }

    // MARK: - Load / save / delete

    private func load() {
        do {
            content = try PromptExtension.read(projectRoot: projectPath)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            content = ""
        }
    }

    private func scheduleSave(_ newValue: String) {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            do {
                try PromptExtension.write(projectRoot: projectPath, content: newValue)
                lastError = nil
            } catch {
                lastError = "save failed: \(error.localizedDescription)"
            }
        }
    }

    private func deleteFile() {
        do {
            try PromptExtension.delete(projectRoot: projectPath)
            content = ""
            lastError = nil
        } catch {
            lastError = "delete failed: \(error.localizedDescription)"
        }
    }
}

/// Filesystem helpers for `.claude/prompt-extension.md`. Local
/// local copy of `PromptExtension` so this view doesn't depend on the
/// `Orchestrator` executable target. Same on-disk layout — the app writes
/// are stable.
enum PromptExtension {
    static func path(projectRoot: String) -> String {
        let dir = (projectRoot as NSString).appendingPathComponent(".claude")
        return (dir as NSString).appendingPathComponent("prompt-extension.md")
    }

    /// Returns "" if the file is missing — same shape the editor wants
    /// for the "no extension yet" empty state.
    static func read(projectRoot: String) throws -> String {
        let p = path(projectRoot: projectRoot)
        if !FileManager.default.fileExists(atPath: p) { return "" }
        return try String(contentsOfFile: p, encoding: .utf8)
    }

    static func write(projectRoot: String, content: String) throws {
        let dir = (projectRoot as NSString).appendingPathComponent(".claude")
        try FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true
        )
        try content.write(
            toFile: path(projectRoot: projectRoot),
            atomically: true,
            encoding: .utf8
        )
    }

    static func delete(projectRoot: String) throws {
        let p = path(projectRoot: projectRoot)
        if FileManager.default.fileExists(atPath: p) {
            try FileManager.default.removeItem(atPath: p)
        }
    }
}
