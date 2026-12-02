import SwiftUI
import OrchestratorDatabases
import OrchestratorUI

/// The console tabs: select, close (×), rename by double-click, "+" for a
/// new one on the selected connection.
struct ConsoleTabsBar: View {
    @ObservedObject var workspace: DatabaseWorkspace
    let model: DatabasesPageModel
    @State private var renaming: UUID?
    @State private var draft = ""
    @FocusState private var renameFocused: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(workspace.consoles) { tab in
                    tabView(tab)
                }
                IconButton(symbol: "plus", help: "New console") {
                    workspace.openConsole(connectionID: workspace.selectedConnectionID)
                }
            }
            .padding(.horizontal, AppShellTokens.paddingS)
            .padding(.vertical, 4)
        }
        .background(Color.primary.opacity(0.03), in: Rectangle())
    }

    private func tabView(_ tab: ConsoleTab) -> some View {
        let selected = tab.id == workspace.selectedConsole?.id
        return HStack(spacing: 6) {
            if renaming == tab.id {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .scaledFont(.system(size: 12))
                    .frame(width: 120)
                    .focused($renameFocused)
                    .onSubmit { commit(tab.id) }
                    .onExitCommand { renaming = nil }
                    .onChange(of: renameFocused) { _, focused in if !focused { commit(tab.id) } }
            } else {
                Text(tab.title)
                    .scaledFont(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                if tab.savedQueryID != nil {
                    Image(systemName: "bookmark.fill").scaledFont(.system(size: 8)).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            Button {
                model.dropRun("console:\(tab.id.uuidString)")
                workspace.closeConsole(tab.id)
            } label: {
                Image(systemName: "xmark").scaledFont(.system(size: 8, weight: .bold)).foregroundStyle(AppShellTokens.tertiaryInk)
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        // Inside the page's content sheet: a lifted platter, not glass.
        .segmentHighlight(isSelected: selected)
        .contentShape(Capsule())
        .onTapGesture(count: 2) {
            draft = tab.title
            renaming = tab.id
            renameFocused = true
        }
        .onTapGesture { workspace.selectedConsoleID = tab.id }
        .contextMenu {
            Button("Rename") {
                draft = tab.title
                renaming = tab.id
                renameFocused = true
            }
            Button("Duplicate") {
                workspace.openConsole(title: tab.title + " copy", sql: tab.sql, connectionID: tab.connectionID, parameterValues: tab.parameterValues)
            }
            Divider()
            Button("Close") {
                model.dropRun("console:\(tab.id.uuidString)")
                workspace.closeConsole(tab.id)
            }
        }
    }

    private func commit(_ id: UUID) {
        guard renaming == id else { return }
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { workspace.updateConsole(id) { $0.title = name } }
        renaming = nil
    }
}
