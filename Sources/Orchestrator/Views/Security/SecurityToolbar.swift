import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorSecurity

/// The Security tab's toolbar over the content column: one sync chip per
/// source (age, error state, off), search, Sync now. Only while the tab is
/// current; it sits next to `ProjectsToolbar` in `ContentView`'s one toolbar.
struct SecurityToolbar: ToolbarContent {
    @ObservedObject var state: AppState
    @ObservedObject var store: SecurityStore

    var body: some ToolbarContent {
        if state.currentTab == .security {
            ToolbarItem(placement: .navigation) {
                // The toolbar item's own Liquid Glass capsule holds the chips.
                SecuritySyncChips(chips: SecuritySyncChip.chips(statuses: store.feedStatuses, settings: store.settings))
                    .padding(.horizontal, AppShellTokens.paddingXS)
            }
            ToolbarItem(placement: .primaryAction) {
                SecurityToolbarSearch(ui: state.security)
            }
            ToolbarItem(placement: .primaryAction) {
                let syncing = store.feedStatuses.values.contains { $0.running }
                Button {
                    Task { await store.syncNow() }
                } label: {
                    if syncing {
                        // The native spinner animates in Core Animation.
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .help("Fetch the CVE List, KEV, EPSS and OSV now")
                .disabled(syncing)
            }
        }
    }
}

private struct SecurityToolbarSearch: View {
    @ObservedObject var ui: SecurityTabUIState

    var body: some View {
        // Inside the toolbar item's glass: a plain field with its glyph.
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(AppShellTokens.secondaryInk)
            TextField("Search", text: $ui.search)
                .textFieldStyle(.plain)
        }
        .padding(.horizontal, AppShellTokens.paddingS)
        .frame(width: 180)
    }
}

/// "CVE List · 2 min ago" chips; red text when a source errored, dimmed when off.
struct SecuritySyncChips: View {
    let chips: [SecuritySyncChip]

    var body: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            ForEach(chips) { chip in
                SecuritySyncChipView(chip: chip)
            }
        }
    }
}

struct SecuritySyncChipView: View {
    let chip: SecuritySyncChip

    var body: some View {
        HStack(spacing: 4) {
            if chip.isSyncing {
                ProgressView().controlSize(.mini).frame(width: 10, height: 10)
            } else {
                Circle().fill(dot).frame(width: 6, height: 6)
            }
            Text(text)
                .scaledFont(.system(size: 11, weight: .medium))
                .foregroundStyle(chip.enabled ? (chip.error == nil ? Color.primary : Color.red) : Color.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .help(help)
        .opacity(chip.enabled ? 1 : 0.6)
    }

    private var text: String {
        guard chip.enabled else { return "\(chip.label) · off" }
        if chip.isSyncing { return "\(chip.label) · syncing" }
        if chip.error != nil { return "\(chip.label) · error" }
        return "\(chip.label) · \(SecurityFormatting.ago(chip.lastOKAt))"
    }

    private var dot: Color {
        guard chip.enabled else { return AppShellTokens.mutedDot }
        if chip.error != nil { return AppShellTokens.dangerDot }
        guard let at = chip.lastOKAt else { return AppShellTokens.mutedDot }
        return Date().timeIntervalSince(at) > 2 * 3600 ? AppShellTokens.warningDot : AppShellTokens.successDot
    }

    private var help: String {
        var lines = ["\(chip.label): last successful sync \(SecurityFormatting.ago(chip.lastOKAt))"]
        if let error = chip.error { lines.append(error) }
        if !chip.enabled { lines.append("Turned off in Settings → Security") }
        return lines.joined(separator: "\n")
    }
}

#Preview("Sync chips") {
    SecuritySyncChips(chips: SecurityMockData.syncChips)
        .padding()
        .background(AppShellTokens.contentBackground, in: Rectangle())
}
