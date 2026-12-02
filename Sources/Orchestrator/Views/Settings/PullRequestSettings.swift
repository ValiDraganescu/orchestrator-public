import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore
import OrchestratorPullRequests

/// Settings → Pull Requests: how the reviewer reviews. The shared
/// instructions every project gets and one extra section per project, the
/// files `pr_review_instructions` joins on every call (`ReviewInstructions`),
/// so a change reaches the next call of every reviewer, running ones
/// included. Edits save as you type, and the text you stop at is backed up
/// (`snapshot`, two seconds after the last keystroke); the files are re-read
/// when the window comes back to the front, so an edit made elsewhere shows
/// up.
struct PullRequestSettings: View {
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var pullRequests: PullRequestStore
    @State private var shared = ""
    @State private var extra = ""
    @State private var projectID: UUID?
    @State private var saveError: String?
    @State private var confirmReset = false
    @State private var pendingSnapshot: Task<Void, Never>?

    private var instructions: ReviewInstructions { pullRequests.instructions }

    var body: some View {
        Form {
            Section {
                editor($shared, minHeight: 240)
                    .onChange(of: shared) { _, text in save { try instructions.setShared(text) } }
                HStack {
                    Button("Reset to Default…") { confirmReset = true }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([instructions.sharedURL]) }
                    Button("Show Backups") {
                        instructions.snapshot()
                        NSWorkspace.shared.open(instructions.backupsURL)
                    }
                    Spacer()
                }
            } header: {
                Text("Every project")
            } footer: {
                Text("What the reviewer follows in every project. Reviewers read it when they start and when asked to re-read it, so changes need no restart.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            Section {
                Picker("Project", selection: $projectID) {
                    ForEach(store.roots) { root in
                        Text(root.displayTitle).tag(Optional(root.id))
                    }
                }
                if let projectID {
                    editor($extra, minHeight: 140)
                        .onChange(of: extra) { _, text in save { try instructions.setProjectExtra(projectID, text) } }
                }
            } header: {
                Text("This project only")
            } footer: {
                Text("Added after the shared instructions for this project's reviews, and wins where the two disagree: its standards, its traps, what to skip.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            if let saveError {
                Text(saveError).foregroundStyle(.red).scaledFont(.caption)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if projectID == nil { projectID = store.roots.first?.id }
            reload()
        }
        .onChange(of: projectID) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in reload() }
        .onDisappear { instructions.snapshot() }
        .confirmationDialog("Replace the shared instructions with the ones Orchestrator ships?", isPresented: $confirmReset) {
            Button("Reset to Default", role: .destructive) {
                save { shared = try instructions.resetShared() }
            }
        } message: {
            Text("Your edits to the shared instructions are lost. Project sections are kept.")
        }
    }

    private func editor(_ text: Binding<String>, minHeight: CGFloat) -> some View {
        TextEditor(text: text)
            .scaledFont(.system(size: 12, design: .monospaced))
            .scrollContentBackground(.hidden)
            .frame(minHeight: minHeight)
    }

    /// Read both files; the editors' `onChange` then writes back the same
    /// text, which leaves the files as they are.
    private func reload() {
        let disk = instructions.shared()
        if disk != shared { shared = disk }
        let diskExtra = projectID.map(instructions.projectExtra) ?? ""
        if diskExtra != extra { extra = diskExtra }
    }

    private func save(_ write: () throws -> Void) {
        do {
            try write()
            saveError = nil
            pendingSnapshot?.cancel()
            let instructions = instructions
            pendingSnapshot = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await Task.detached { instructions.snapshot() }.value
            }
        } catch {
            saveError = "Couldn't save: \(error.localizedDescription)"
        }
    }
}
