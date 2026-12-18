import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPasswordManager

// MARK: - Detail

/// Top-level Passwords screen content. Owns the sheet anchors for entry
/// edit and CSV import (CLAUDE.md "Sheet hoisting"), and routes between
/// the create-vault / connect-remote / unlock / unlocked branches.
struct PasswordsDetail: View {
    @EnvironmentObject private var pwSelection: PasswordsSelectionState
    @EnvironmentObject private var pwSearch: PasswordsSearchState
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @EnvironmentObject private var shares: VaultShares

    /// Projection + lowercased-haystack memo keyed by entry id and
    /// `modifiedAt`. See `PasswordsListCache` for why this exists.
    @State private var listCache = PasswordsListCache()

    var body: some View {
        let _ = PerfLog.renderScope("PasswordsDetail")
        return ZStack(alignment: .bottom) {
            // No ground of its own: lists and cards sit on the window's.
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let toast = pwSelection.passwordToast {
                ToastBubble(text: toast)
                    .padding(.bottom, AppShellTokens.paddingXL)
                    .transition(.opacity)
            }
        }
        .sheet(item: $pwSelection.entryEditTarget) { target in
            EntryEditSheet(entry: target.entry, isNew: target.isNew, duplicateOf: target.duplicateOf) { id in
                if target.duplicateOf != nil { pwSelection.selectedEntryID = id }
            }
            .environmentObject(passwordVM)
        }
        .sheet(isPresented: $pwSelection.showCSVImport) {
            CSVImportView(viewModel: passwordVM)
                .frame(minWidth: 480, minHeight: 360)
        }
        .sheet(isPresented: $pwSelection.showVaultEncryption) {
            VaultEncryptionSheet()
                .environmentObject(passwordVM)
        }
        .task {
            // Probe the phone link once per appearance if we don't already
            // have an answer and there's no local vault. 
            // `.task` in PasswordSidebarView.
            if passwordVM.vaultExists { return }
            if passwordVM.remoteProbe != nil { return }
            let result = await passwordVM.probeRemoteVault()
            passwordVM.remoteProbe = result
        }
    }

    @ViewBuilder
    private var content: some View {
        if passwordVM.isUnlocked {
            unlockedLayout
        } else if passwordVM.vaultExists {
            UnlockFlow()
        } else if passwordVM.forceLocalCreate {
            CreateVaultFlow(onConnectRemote: nil)
        } else {
            switch passwordVM.remoteProbe {
            case .remoteHasVault:
                ConnectRemoteVaultFlow()
            case .remoteEmpty, .unreachable, .macVaultLocked:
                CreateVaultFlow(onConnectRemote: nil)
            case .none:
                probingPlaceholder
            }
        }
    }

    private var probingPlaceholder: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            ProgressView().controlSize(.small)
            Text("Checking remote vault\u{2026}")
                .scaledFont(.caption.monospaced())
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var unlockedLayout: some View {
        if pwSelection.passwordSidebarSelection == .age {
            AgeWorkspaceView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            entriesLayout
        }
    }

    private var entriesLayout: some View {
        HStack(spacing: 0) {
            // The entries on a content sheet, the entry's cards beside it
            // on the window's ground.
            entryList
                .contentSheet()
                .padding([.leading, .bottom], AppShellTokens.paddingM)
                .scrollsUnderFloatingBars()
                .frame(width: 320)
            rightPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var entryList: some View {
        // Compute once per render — body reads it twice (the List
        // ForEach and the empty-state branch), and the result is
        // identical within a single body evaluation.
        let entries = filteredEntries
        return VStack(spacing: 0) {
            listToolbar
            Divider()
            PasswordsEntryList(
                entries: entries,
                selectedEntryID: pwSelection.selectedEntryID,
                onSelectEntry: { id in pwSelection.selectedEntryID = id },
                cache: listCache,
                sharedEntryIDs: shares.sharedEntryIDs,
                emptyContent: AnyView(emptyListState)
            )
        }
        .onAppear { listCache.prune(retaining: passwordVM.allEntries) }
        .onChange(of: passwordVM.allEntries.count) { _, _ in
            listCache.prune(retaining: passwordVM.allEntries)
        }
    }

    @ViewBuilder
    private var emptyListState: some View {
        switch pwSelection.passwordSidebarSelection {
        case .all:
            if pwSearch.passwordSearch.isEmpty {
                EmptyState(
                    icon: "key",
                    iconSize: 22,
                    iconColor: Color.secondary.opacity(0.5),
                    title: "No entries yet",
                    message: "Use the \u{2018}+ New Entry\u{2019} button above to add one."
                )
            } else {
                EmptyState(
                    icon: "magnifyingglass",
                    iconSize: 22,
                    iconColor: Color.secondary.opacity(0.5),
                    title: "No matching entries"
                )
            }
        case .favorites:
            EmptyState(
                icon: "star",
                iconSize: 22,
                iconColor: Color.secondary.opacity(0.5),
                title: "No favorites yet",
                message: "Star an entry from its detail view to add it here."
            )
        case .recentlyUsed:
            EmptyState(
                icon: "clock.arrow.circlepath",
                iconSize: 22,
                iconColor: Color.secondary.opacity(0.5),
                title: "No recent entries",
                message: "Copy a password or username to start populating this list."
            )
        case .sharedWithProjects, .sharedWithProject:
            EmptyState(
                icon: "folder.badge.person.crop",
                iconSize: 22,
                iconColor: Color.secondary.opacity(0.5),
                title: "Nothing shared with projects",
                message: "Pick projects under \u{2018}Shared with projects\u{2019} on an entry. Their environments can then take values from it."
            )
        case .age:
            EmptyView()
        case .tag(let tagName):
            EmptyState(
                icon: "tag",
                iconSize: 22,
                iconColor: Color.secondary.opacity(0.5),
                title: "No entries tagged \u{201C}\(tagName)\u{201D}",
                message: "Tag entries from the edit sheet to populate this scope."
            )
        }
    }

    private var listToolbar: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            // Bind the SearchBar's text DIRECTLY to the @Published
            // `pwSearch.passwordSearch` via the projected `$` binding.
            //
            // We previously wrapped this in `Binding(get:set:)` to
            // intercept writes for PerfLog instrumentation and to add
            // a "skip identical write" guard. That was the load-
            // bearing bug: a `Binding(get:set:)` constructed inside
            // `body` has a fresh identity on every render. SwiftUI
            // treats that as "the binding changed" and tears down +
            // recreates the underlying `NSTextField`, which is why
            // each keystroke appeared visibly one-at-a-time and felt
            // like ~1s of lag — the user wasn't waiting on filter
            // cost (1–5ms); they were waiting on AppKit to rebuild
            // the text field per character.
            //
            // The `$` projection is a stable binding owned by the
            // ObservableObject, so SearchBar's NSTextField survives
            // across renders. The filter is sub-5ms on 800 entries
            // (see PasswordsListCache); the debounce that used to
            // hide this is gone.
            SearchBar(text: $pwSearch.passwordSearch)
            Menu {
                Button {
                    let entry = passwordVM.createEntry()
                    pwSelection.selectedEntryID = entry.id
                    pwSelection.entryEditTarget = EntryEditTarget(id: entry.id, entry: entry, isNew: true)
                } label: {
                    Label("New Entry", systemImage: "plus")
                }
                Divider()
                Button {
                    pwSelection.showCSVImport = true
                } label: {
                    Label("Import CSV\u{2026}", systemImage: "square.and.arrow.down")
                }
                Button {
                    pwSelection.showVaultEncryption = true
                } label: {
                    Label("Vault Encryption\u{2026}", systemImage: "lock.shield")
                }
                Divider()
                Button(role: .destructive) {
                    passwordVM.lock()
                    pwSelection.selectedEntryID = nil
                } label: {
                    Label("Lock Vault", systemImage: "lock")
                }
            } label: {
                Image(systemName: "plus")
                    .scaledFont(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("New entry, import, or lock vault")
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, AppShellTokens.paddingS)
    }

    /// Scope-filter against the real entries (cheap struct-field
    /// reads) — never touches the adapter.
    private var scopedRealEntries: [PasswordEntry] {
        let live = passwordVM.allEntries
        switch pwSelection.passwordSidebarSelection {
        case .all:
            return live
        case .favorites:
            return live.filter { $0.favorite }
        case .recentlyUsed:
            return live
                .filter { $0.lastUsedAt != nil }
                .sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
                .prefix(10)
                .map { $0 }
        case .sharedWithProjects:
            let ids = shares.sharedEntryIDs
            return live.filter { ids.contains($0.id) }
        case .sharedWithProject(let projectID):
            let ids = shares.entries(sharedWith: projectID)
            return live.filter { ids.contains($0.id) }
        case .tag(let name):
            return live.filter { $0.tags.contains(name) }
        case .age:
            return []
        }
    }

    /// Scope + search filter on real entries. Returns a plain
    /// `[PasswordEntry]` — the row resolves its `MockPasswordEntry`
    /// projection from `listCache` inside `PasswordsEntryList`, so
    /// SwiftUI sees a stable, Equatable element type and can skip
    /// re-diffing unchanged rows. The previous tuple shape forced
    /// SwiftUI to treat every render as a fresh value sequence.
    private var filteredEntries: [PasswordEntry] {
        let scopeTag = perfScopeTag
        let hasSearch = !pwSearch.passwordSearch.isEmpty
        let inputCount = passwordVM.allEntries.count
        let label = "PasswordsDetail.filteredEntries(scope: \(scopeTag), search: \(hasSearch)) input=\(inputCount)"
        let result = PerfLog.measure(label) { () -> [PasswordEntry] in
            let scoped = scopedRealEntries
            let q = pwSearch.passwordSearch.lowercased()
            if q.isEmpty { return scoped }
            return scoped.filter { listCache.searchHaystack(for: $0).contains(q) }
        }
        PerfLog.flushCounters("PasswordsDetail.filteredEntries output=\(result.count)")
        return result
    }

    private var perfScopeTag: String {
        switch pwSelection.passwordSidebarSelection {
        case .all: return "all"
        case .favorites: return "favorites"
        case .recentlyUsed: return "recent"
        case .sharedWithProjects: return "shared"
        case .sharedWithProject: return "sharedProject"
        case .tag: return "tag"
        case .age: return "age"
        }
    }

    @ViewBuilder
    private var rightPane: some View {
        if let id = pwSelection.selectedEntryID, let real = passwordVM.allEntries.first(where: { $0.id == id }) {
            // Rebuilt when the entry is saved: `PasswordEntry ==` compares
            // ids only, so an edit (a new entry's first save) left the old
            // title and fields on screen until it was picked again. The
            // vault's key id rebuilds it after a key change, which re-seals
            // every field without touching `modifiedAt`.
            let viewed = pwSelection.viewedAttachments[real.id].flatMap { id in real.attachments.first { $0.id == id } }
            HStack(spacing: 0) {
                PasswordsLiveEntryDetail(entry: real)
                    .id("\(real.id)|\(real.modifiedAt.timeIntervalSince1970)|\(passwordVM.vaultKeyID)")
                    .frame(minWidth: 0, maxWidth: viewed == nil ? .infinity : 560)
                if let viewed {
                    // The attachment's viewer fills the room beside the
                    // entry, on its own content sheet like the list.
                    VaultAttachmentViewer(attachment: viewed, toast: showToast)
                        .id(viewed.id)
                        .contentSheet()
                        .padding([.trailing, .bottom], AppShellTokens.paddingM)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            switch pwSelection.passwordSidebarSelection {
            case .all:
                VaultDashboardView()
            case .favorites, .recentlyUsed, .tag, .sharedWithProjects, .sharedWithProject, .age:
                EmptyState(
                    icon: "rectangle.dashed.and.paperclip",
                    title: "Pick an entry",
                    message: "Choose a credential from \(scopeLabel) in the list to view its details."
                )
            }
        }
    }

    private func showToast(_ message: String) {
        pwSelection.passwordToast = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if pwSelection.passwordToast == message { pwSelection.passwordToast = nil }
        }
    }

    private var scopeLabel: String {
        switch pwSelection.passwordSidebarSelection {
        case .all: return "All Items"
        case .favorites: return "Favorites"
        case .recentlyUsed: return "Recently Used"
        case .sharedWithProjects: return "Shared with projects"
        case .sharedWithProject: return "this project\u{2019}s shared entries"
        case .tag(let name): return name
        case .age: return "Age Encryption"
        }
    }
}

private struct ToastBubble: View {
    let text: String
    var body: some View {
        Text(text)
            .scaledFont(.caption)
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingS)
            // Floats over content: the system's glass (a toast: no control).
            .glassCapsule(interactive: false)
    }
}
