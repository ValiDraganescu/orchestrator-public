import SwiftUI

/// Vault entry list. iOS-styled: NavigationStack + searchable. Tapping a
/// row pushes `EntryDetailView`. Swipe-to-delete + new-entry toolbar.
struct EntryListView: View {
    @EnvironmentObject private var vm: PasswordManagerViewModel
    @EnvironmentObject private var appState: AppState
    @State private var presentedEntry: PasswordEntry?
    /// True when `presentedEntry` was just created via the + button —
    /// the detail sheet then opens straight in edit mode.
    @State private var presentedIsNew = false

    var body: some View {
        NavigationStack {
            List {
                // A key switch running, or one that couldn't run (sync is
                // paused until it does): `PasswordManagerViewModel+VaultKey`.
                if vm.vaultKeyChangeRunning || vm.vaultKeyNotice != nil {
                    Section {
                        HStack(spacing: 10) {
                            if vm.vaultKeyChangeRunning {
                                ProgressView()
                                Text("Switching to your Mac's encryption key…")
                            } else if let notice = vm.vaultKeyNotice {
                                Label(notice, systemImage: "lock.shield").foregroundStyle(.orange)
                            }
                        }
                    }
                }
                if vm.filteredEntries.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "No entries",
                            systemImage: "lock.shield",
                            description: Text("Tap + to add your first entry.")
                        )
                    }
                } else {
                    ForEach(vm.filteredEntries) { entry in
                        Button {
                            presentedIsNew = false
                            presentedEntry = entry
                        } label: {
                            EntryRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                vm.deleteEntry(entry)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $vm.searchText, prompt: "Search entries")
            .navigationTitle("Vault")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Lock", systemImage: "lock") { vm.lock() }
                        Button("Forget Device", systemImage: "iphone.slash", role: .destructive) {
                            appState.unpair()
                        }
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        presentedIsNew = true
                        presentedEntry = vm.createEntry()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $presentedEntry) { entry in
                NavigationStack {
                    EntryDetailView(entryID: entry.id, startEditing: presentedIsNew)
                }
            }
            .alert("Error", isPresented: errorBinding, actions: {
                Button("OK") { vm.errorMessage = nil }
            }, message: {
                Text(vm.errorMessage ?? "")
            })
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { vm.errorMessage != nil },
            set: { newValue in if !newValue { vm.errorMessage = nil } }
        )
    }
}

/// Static row — does NOT subscribe to a per-second pulse. The TOTP key
/// glyph is just an availability hint; the live code lives in
/// `EntryDetailView.TOTPDisplay`, which manages its own ticker.
private struct EntryRow: View {
    let entry: PasswordEntry

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "globe")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title.isEmpty ? "Untitled" : entry.title)
                    .font(.body)
                if !entry.username.isEmpty {
                    Text(entry.username)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if entry.hasTOTP {
                Image(systemName: "key.viewfinder")
                    .foregroundStyle(.tint)
            }
        }
        .contentShape(Rectangle())
    }
}
