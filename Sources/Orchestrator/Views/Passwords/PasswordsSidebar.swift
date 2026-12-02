import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPasswordManager

// MARK: - Sidebar

struct PasswordsSidebar: View {
    /// We deliberately do NOT inject `PasswordsSearchState` here — the
    /// sidebar doesn't read the search term, and pulling it in would
    /// re-subscribe to its `objectWillChange`, putting us back where we
    /// started (every keystroke re-rendering the sidebar). The split
    /// in `PasswordsState.swift` exists for exactly this reason.
    @EnvironmentObject private var pwSelection: PasswordsSelectionState
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @EnvironmentObject private var shares: VaultShares
    // Stored, not `@State`: the sidebar is unmounted while the tab is
    // hidden (`WhileShown`), and the sections must come back as left.
    @AppStorage("passwords.vaultExpanded") private var vaultExpanded = true
    @AppStorage("passwords.sharedExpanded") private var sharedExpanded = true
    @AppStorage("passwords.tagsExpanded") private var tagsExpanded = true
    @AppStorage("passwords.toolsExpanded") private var toolsExpanded = true

    /// Live count of entries from the real vault — drives the "All
    /// Items" row label. Returns zero while the vault is locked.
    private var liveEntryCount: Int { passwordVM.allEntries.count }

    /// Number of favorited entries — drives the Favorites count chip.
    private var favoritesCount: Int {
        PerfLog.measure("PasswordsSidebar.favoritesCount input=\(passwordVM.allEntries.count)") {
            passwordVM.allEntries.filter(\.favorite).count
        }
    }

    /// Recently-used entries, capped at 10 (matches the right-pane
    /// filter so the chip count is honest).
    private var recentlyUsedCount: Int {
        PerfLog.measure("PasswordsSidebar.recentlyUsedCount input=\(passwordVM.allEntries.count)") {
            let used = passwordVM.allEntries.filter { $0.lastUsedAt != nil }
            return min(used.count, 10)
        }
    }

    /// Entries shared with at least one project (live ones only: a deleted
    /// entry's shares linger in `VaultShares` harmlessly).
    private var sharedCount: Int {
        PerfLog.measure("PasswordsSidebar.sharedCount input=\(passwordVM.allEntries.count)") {
            let ids = shares.sharedEntryIDs
            return ids.isEmpty ? 0 : passwordVM.allEntries.filter { ids.contains($0.id) }.count
        }
    }

    /// Aggregated tag inventory from the live vault. Each tag is shown
    /// once with the number of entries using it. Sorted by name so the
    /// list is stable across refreshes.
    private var liveTags: [(name: String, count: Int)] {
        PerfLog.measure("PasswordsSidebar.liveTags input=\(passwordVM.allEntries.count)") {
            var counts: [String: Int] = [:]
            for entry in passwordVM.allEntries {
                for tag in entry.tags {
                    counts[tag, default: 0] += 1
                }
            }
            return counts
                .map { (name: $0.key, count: $0.value) }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    var body: some View {
        let _ = PerfLog.renderScope("PasswordsSidebar")
        return VStack(spacing: 0) {
            // Reserve the title-bar inset zone so the NavigationSplitView
            // sidebar toggle (drawn by AppKit on top of the column at a
            // fixed window-relative position) lands above the sidebar's
            // own content rather than overlapping the lock pill. The
            // Projects sidebar gets this for free because its header is
            // tall enough; Passwords' lock pill is too short and slides
            // up under the toggle without this spacer.
            Color.clear
                .frame(height: AppShellTokens.titleBarInsetHeight)
            if passwordVM.isUnlocked {
                lockHeader
                Divider()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: AppShellTokens.paddingM)
                    SidebarSection(title: "Vault", style: .live, isExpanded: $vaultExpanded) {
                        overviewRow(.all, icon: .symbol("tray.full"), label: "All Items", count: liveEntryCount)
                        overviewRow(.favorites, icon: .symbolTinted(name: "star.fill", color: .yellow), label: "Favorites", count: favoritesCount)
                        overviewRow(
                            .recentlyUsed,
                            icon: .symbol("clock.arrow.circlepath"),
                            label: "Recently Used",
                            count: recentlyUsedCount
                        )
                    }
                    Spacer(minLength: AppShellTokens.paddingXL)
                    SidebarSection(title: "Shared", style: .live, isExpanded: $sharedExpanded) {
                        sharedRow
                        SharedProjectRows(
                            selection: pwSelection.passwordSidebarSelection,
                            liveIDs: shares.projectsByEntry.isEmpty ? [] : Set(passwordVM.allEntries.map(\.id)),
                            onSelect: { writeScope(.sharedWithProject($0), source: "sharedProjectRow") }
                        )
                    }
                    Spacer(minLength: AppShellTokens.paddingXL)
                    SidebarSection(title: "Tools", style: .live, isExpanded: $toolsExpanded) {
                        overviewRow(.age, icon: .symbol("lock.doc"), label: "Age Encryption",
                                    count: passwordVM.ageIdentities.count)
                        if let open = passwordVM.ageOpenFile {
                            SidebarRow(
                                id: "age-open-file",
                                isSelected: false,
                                label: open.filename,
                                icon: .symbolTinted(name: "lock.open.fill", color: .green),
                                onTap: { writeScope(.age, source: "ageOpenFile") },
                                trailing: {
                                    IconButton(symbol: "xmark", help: "Close \(open.filename)") {
                                        passwordVM.closeAgeFile()
                                    }
                                }
                            )
                            .padding(.leading, AppShellTokens.paddingL)
                            .help("Open in memory; close to drop its decrypted bytes")
                        }
                    }
                    Spacer(minLength: AppShellTokens.paddingXL)
                    SidebarSection(title: "Tags", style: .live, isExpanded: $tagsExpanded) {
                        if liveTags.isEmpty {
                            Text("Add tags to entries to see them here.")
                                .scaledFont(.caption)
                                .foregroundStyle(AppShellTokens.tertiaryInk)
                                .padding(.horizontal, 14)
                                .padding(.vertical, AppShellTokens.paddingXS)
                        } else {
                            ForEach(liveTags, id: \.name) { tag in
                                liveTagRow(tag.name, count: tag.count)
                            }
                        }
                    }
                    Spacer(minLength: AppShellTokens.paddingXXL)
                }
            }
            Divider()
            PhoneLinkStatusFooter()
        }
    }

    /// Top pill row shown only when the vault is unlocked. Visually
    /// adopts the DesignLab `VaultLockPill` shape: green dot + "Unlocked"
    /// label + a trailing lock icon button. Clicking the pill locks the
    /// vault.
    private var lockHeader: some View {
        Button {
            passwordVM.lock()
        } label: {
            HStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: "lock.open.fill")
                    .scaledFont(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.green)
                Text("Vault Unlocked")
                    .scaledFont(.system(size: 12, weight: .semibold))
                Spacer()
                Image(systemName: "lock")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingM)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Lock vault now")
    }

    private func overviewRow(
        _ item: VaultSidebarSelection,
        icon: SidebarRowIcon,
        label: String,
        count: Int
    ) -> some View {
        let isSelected = pwSelection.passwordSidebarSelection == item
        return SidebarRow(
            id: item,
            isSelected: isSelected,
            label: label,
            icon: icon,
            onTap: {
                writeScope(item, source: "overviewRow(\(label))")
            },
            trailing: { SidebarRowCount(count: count, isSelected: isSelected) }
        )
    }

    /// "Shared with projects": every entry some project may use in its
    /// environments; the rows under it narrow to one project.
    private var sharedRow: some View {
        let isSelected = pwSelection.passwordSidebarSelection == .sharedWithProjects
        return SidebarRow(
            id: VaultSidebarSelection.sharedWithProjects,
            isSelected: isSelected,
            label: "Shared with projects",
            icon: .custom(AnyView(
                ZStack {
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall, style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                    Image(systemName: "folder.badge.person.crop")
                        .scaledFont(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 18, height: 18)
            )),
            onTap: {
                writeScope(.sharedWithProjects, source: "sharedRow")
            },
            trailing: {
                SidebarRowCount(count: sharedCount, isSelected: isSelected)
                    .help("Entries your projects' environments can take values from")
            }
        )
    }

    /// Row for a live tag aggregated from the real vault. The hue is
    /// derived from a stable hash of the tag name so the colour is
    /// consistent across refreshes without the user picking one.
    private func liveTagRow(_ name: String, count: Int) -> some View {
        let item = VaultSidebarSelection.tag(name)
        let isSelected = pwSelection.passwordSidebarSelection == item
        return SidebarRow(
            id: item,
            isSelected: isSelected,
            label: name,
            icon: .colorDot(Self.color(forTag: name)),
            onTap: {
                writeScope(item, source: "liveTagRow(\(name))")
            },
            trailing: { SidebarRowCount(count: count, isSelected: isSelected) }
        )
    }

    /// Single scope-write chokepoint so every sidebar tap funnels
    /// through one PerfLog-instrumented function. The early-return on
    /// "same scope" guard is the load-bearing fix for the cascading-
    /// render bug: if a user clicks the row they're already on (or
    /// SidebarRow re-fires `onTap` from a layout cycle), the previous
    /// code blindly re-assigned both `@Published` properties and
    /// pushed two `objectWillChange` events through SwiftUI — and
    /// because `objectWillChange` does not deduplicate by value, that
    /// produced two extra `PasswordsDetail` body evaluations per click.
    /// We log every write site so the next perf trace shows precisely
    /// which row produced which write, and we skip writes that change
    /// nothing.
    private func writeScope(_ item: VaultSidebarSelection, source: String) {
        let prior = pwSelection.passwordSidebarSelection
        if prior == item && pwSelection.selectedEntryID == nil {
            PerfLog.event("pwSelection scope-write SKIPPED \(source) (same as current \(item))")
            return
        }
        PerfLog.event("pwSelection.passwordSidebarSelection = \(item) (from \(source), prior=\(prior))")
        pwSelection.passwordSidebarSelection = item
        if pwSelection.selectedEntryID != nil {
            PerfLog.event("pwSelection.selectedEntryID = nil (from \(source))")
            pwSelection.selectedEntryID = nil
        }
    }

    /// Stable color hash for a tag name — same input always picks the
    /// same swatch so the sidebar doesn't flicker between refreshes.
    private static func color(forTag name: String) -> Color {
        var hash: UInt32 = 5381
        for byte in name.utf8 {
            hash = (hash &* 33) &+ UInt32(byte)
        }
        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.55, brightness: 0.75)
    }
}

/// One sidebar row per project that has entries shared with it. Its own
/// view so only it observes `TerminalStore` (for the project names).
private struct SharedProjectRows: View {
    let selection: VaultSidebarSelection
    let liveIDs: Set<String>
    let onSelect: (UUID) -> Void
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var shares: VaultShares

    var body: some View {
        ForEach(rows, id: \.root.id) { row in
            let item = VaultSidebarSelection.sharedWithProject(row.root.id)
            let isSelected = selection == item
            SidebarRow(
                id: item,
                isSelected: isSelected,
                label: row.root.displayTitle,
                icon: .symbol("folder"),
                onTap: { onSelect(row.root.id) },
                trailing: { SidebarRowCount(count: row.count, isSelected: isSelected) }
            )
            .padding(.leading, AppShellTokens.paddingL)
        }
    }

    private var rows: [(root: RootProject, count: Int)] {
        guard !shares.projectsByEntry.isEmpty else { return [] }
        return store.roots.compactMap { root in
            let count = shares.entries(sharedWith: root.id).intersection(liveIDs).count
            return count > 0 ? (root, count) : nil
        }
        .sorted { $0.root.displayTitle.localizedCaseInsensitiveCompare($1.root.displayTitle) == .orderedAscending }
    }
}
