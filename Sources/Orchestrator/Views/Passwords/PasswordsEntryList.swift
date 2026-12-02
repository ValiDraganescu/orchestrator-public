import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPasswordManager

// Entry list — native macOS List, backed by NSTableView.
//
// Performance discipline (cf. the macOS list guidance):
// - Stable, cheap-to-hash identity (PasswordEntry.id is a String).
// - PasswordEntry conforms to Equatable so SwiftUI can skip re-diffing
//   unchanged rows.
// - Row body is lightweight: the MockPasswordEntry projection is
//   resolved from a memoised cache (PasswordsListCache) keyed by id +
//   modifiedAt, not recomputed per render.
// - No `.task(id:)` on the List: it provoked NSTableView reentrancy
//   warnings during scope flips (the task body fired while NSTableView
//   was mid-cellForRow). Commit-phase telemetry now rides on
//   PasswordsDetail's already-instrumented filteredEntries measure.
// - `.transaction { $0.animation = nil }` suppresses the implicit
//   row-insert/remove tween that compounded the perceived hitch.
struct PasswordsEntryList: View {
    let entries: [PasswordEntry]
    let selectedEntryID: PasswordEntry.ID?
    let onSelectEntry: (PasswordEntry.ID) -> Void
    let cache: PasswordsListCache
    let sharedEntryIDs: Set<String>
    let emptyContent: AnyView

    var body: some View {
        if entries.isEmpty {
            ScrollView {
                emptyContent
                    .padding(.vertical, AppShellTokens.paddingXL)
            }
        } else {
            List {
                ForEach(entries, id: \.id) { entry in
                    PasswordEntryRow(
                        entry: cache.projected(for: entry),
                        shared: sharedEntryIDs.contains(entry.id),
                        isSelected: selectedEntryID == entry.id,
                        onSelect: { onSelectEntry(entry.id) }
                    )
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .transaction { $0.animation = nil }
        }
    }
}
