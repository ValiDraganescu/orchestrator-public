import AppKit
import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// Notes tab sidebar: record button (⇧⌥Space), search, the note list
/// (newest first), and a footer with the monitor setup for "screenshot N"
/// and the notes folder. Also installs the system-wide ⇧⌥Space hotkey —
/// the tab ZStack keeps this view mounted for the app's lifetime.
struct NotesSidebar: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var library = NotesLibrary.shared
    @ObservedObject private var notes = NoteTakingController.shared
    @State private var showMonitors = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: AppShellTokens.titleBarInsetHeight)
            header
                .padding(.horizontal, AppShellTokens.paddingL)
                .padding(.bottom, AppShellTokens.paddingM)
            SearchBar(placeholder: "Search notes\u{2026}", text: $library.search)
                .padding(.horizontal, AppShellTokens.paddingL)
                .padding(.bottom, AppShellTokens.paddingM)
            Divider()
            list
            Divider()
            footer
        }
        .onAppear {
            library.reload()
            notes.installHotkey {
                // From inside Orchestrator, bring the Notes tab up so the
                // note is seen growing; from another app, stay out of the way.
                if NSApp.isActive, !notes.isActive { state.currentTab = .notes }
                notes.toggle()
            }
            VoiceHUD.shared.start()
        }
        .onChange(of: state.currentTab) { _, tab in
            if tab == .notes {
                library.reload()
                MonitorAssignments.shared.refresh()
            }
        }
    }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            Button {
                notes.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: notes.isActive ? "stop.fill" : "mic.fill")
                        .scaledFont(.system(size: 11, weight: .semibold))
                    Text(recordLabel)
                        .scaledFont(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                    Text("⇧⌥Space")
                        .scaledFont(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(notes.isActive ? Color.red.opacity(0.22) : Color.accentColor.opacity(0.18))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(notes.phase == .finishing)
            .help(notes.isActive
                  ? "End the note-taking session (⇧⌥Space works from any app)"
                  : "Start a voice note (⇧⌥Space from any app). Say \u{201C}screenshot 1\u{201D} / \u{201C}screenshot 2\u{201D} to capture a monitor; silence never ends it.")

            IconButton(symbol: "square.and.pencil", help: "New text note", size: 13) {
                library.createNote()
            }
        }
    }

    private var recordLabel: String {
        switch notes.phase {
        case .idle: return "Record note"
        case .recording: return "Stop recording"
        case .finishing: return "Saving\u{2026}"
        }
    }

    private var list: some View {
        List(selection: $library.selectedID) {
            ListTopInset()
            ForEach(library.filtered) { note in
                NoteRow(note: note, isRecording: notes.activeNoteID == note.id, isTitling: library.titling.contains(note.id))
                    .tag(note.id)
                    .contextMenu {
                        Button("Copy as Markdown") { library.copyMarkdown(note.id) }
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: note.folder)])
                        }
                        Button("Copy Folder Path") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(note.folder, forType: .string)
                        }
                        Button("Generate Title") { library.generateTitle(for: note.id, onlyIfUntitled: false) }
                            .disabled(notes.activeNoteID == note.id || library.titling.contains(note.id))
                        Divider()
                        Button("Move to Trash", role: .destructive) { library.trash(note.id) }
                            .disabled(notes.activeNoteID == note.id)
                    }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if library.filtered.isEmpty {
                Text(library.search.isEmpty
                     ? "No notes yet.\nPress ⇧⌥Space anywhere and start talking."
                     : "No notes match \u{201C}\(library.search)\u{201D}.")
                    .scaledFont(.callout)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
    }

    private var footer: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Button {
                showMonitors.toggle()
            } label: {
                Label("Monitors", systemImage: "display.2")
                    .scaledFont(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppShellTokens.secondaryInk)
            .help("Choose which display is monitor 1, 2, … for \u{201C}screenshot N\u{201D}")
            .solidPopover(isPresented: $showMonitors, arrowEdge: .top) {
                NotesSettingsPopover()
            }
            Spacer()
            Text("\(library.notes.count) note\(library.notes.count == 1 ? "" : "s")")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.tertiaryInk)
            IconButton(symbol: "folder", help: "Open the notes folder in Finder") {
                library.revealRoot()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
    }
}

/// One note in the list: title, date + screenshot count, first paragraph.
private struct NoteRow: View {
    let note: NoteStore.Summary
    let isRecording: Bool
    let isTitling: Bool

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                if isRecording {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                }
                Text(note.title)
                    .scaledFont(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if isTitling {
                    ProgressView().controlSize(.mini)
                        .help("Claude Haiku is naming this note")
                }
            }
            HStack(spacing: 6) {
                Text(Self.dateFormatter.string(from: note.createdAt))
                if note.imageCount > 0 {
                    Label("\(note.imageCount)", systemImage: "photo")
                        .labelStyle(.titleAndIcon)
                }
            }
            .scaledFont(.system(size: 10))
            .foregroundStyle(AppShellTokens.secondaryInk)
            if !note.preview.isEmpty {
                Text(note.preview)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 3)
    }
}
