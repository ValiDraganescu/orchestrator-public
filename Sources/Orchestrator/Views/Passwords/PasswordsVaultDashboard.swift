import SwiftUI
import OrchestratorCore
import OrchestratorUI
import OrchestratorPasswordManager

// MARK: - Vault dashboard

/// Right-pane dashboard rendered when no entry is selected on the "All
/// Items" scope. Derives every number from the live vault instead of
/// the mock fixtures it shipped with originally.
///
/// Heuristics (documented per-call):
/// * "Weak" = password length < 12.
/// * "Reused" = the same password value appears on ≥2 entries.
/// * "No 2FA" = `entry.totpSecret == nil || isEmpty`.
/// * "Breached" is out of scope (no breach service plumbed); the column
///   stays at 0 with a tooltip explaining why.
/// * "Recently used" = top 5 by `lastUsedAt` desc (falling back to
///   `modifiedAt` for entries that have never been read since the
///   v2 schema migration stamped the column).
/// * "Shared with projects" = entries `VaultShares` shares with a project,
///   each with the projects' names.
struct VaultDashboardView: View {
    @EnvironmentObject private var pwSelection: PasswordsSelectionState
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @EnvironmentObject private var shares: VaultShares
    @EnvironmentObject private var store: TerminalStore

    private var entries: [PasswordEntry] { passwordVM.allEntries }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Vault overview").scaledFont(.title2).bold()
                statRow
                dashboardSection(
                    title: "Needs attention",
                    count: needsAttention.count,
                    hint: nil
                ) {
                    if needsAttention.isEmpty {
                        emptyRow("No issues detected with the current heuristics.")
                    } else {
                        ForEach(needsAttention, id: \.real.id) { tuple in
                            dashboardRow(real: tuple.real, mock: tuple.mock, trailing: AnyView(
                                HStack(spacing: AppShellTokens.paddingXS) {
                                    ForEach(tuple.issues, id: \.self) { issue in
                                        Chip(label: issueLabel(issue), color: issueColor(issue), size: .compact)
                                    }
                                }
                            ))
                        }
                    }
                }
                dashboardSection(
                    title: "Recently used",
                    count: recentlyUsed.count,
                    hint: nil
                ) {
                    if recentlyUsed.isEmpty {
                        emptyRow("Copy a credential to start populating this list.")
                    } else {
                        ForEach(recentlyUsed, id: \.real.id) { tuple in
                            dashboardRow(real: tuple.real, mock: tuple.mock, trailing: AnyView(
                                Text(relativeDays(from: tuple.real.lastUsedAt ?? tuple.real.modifiedAt))
                                    .scaledFont(.system(size: 11))
                                    .foregroundStyle(AppShellTokens.secondaryInk)
                            ))
                        }
                    }
                }
                dashboardSection(
                    title: "Shared with projects",
                    count: sharedWithProjects.count,
                    hint: nil
                ) {
                    if sharedWithProjects.isEmpty {
                        emptyRow("Pick projects under \u{2018}Shared with projects\u{2019} on an entry; their environments can then take values from it.")
                    } else {
                        ForEach(sharedWithProjects, id: \.real.id) { tuple in
                            dashboardRow(real: tuple.real, mock: tuple.mock, trailing: AnyView(
                                Text(projectNames(sharing: tuple.real.id))
                                    .scaledFont(.system(size: 11))
                                    .foregroundStyle(AppShellTokens.secondaryInk)
                                    .lineLimit(1)
                            ))
                        }
                    }
                }
            }
            .frame(maxWidth: 880, alignment: .leading)
            .padding(AppShellTokens.paddingXXL)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Stat tiles

    private var statRow: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            StatCard(label: "Entries", value: "\(entries.count)", icon: "key.horizontal", color: .blue)
            StatCard(label: "With 2FA", value: "\(totpCount)", icon: "lock.shield", color: .green)
            StatCard(label: "Issues", value: "\(needsAttention.count)", icon: "exclamationmark.shield", color: .orange)
            StatCard(label: "Reused", value: "\(reusedSet.count)", icon: "arrow.triangle.2.circlepath", color: .red)
        }
    }

    // MARK: - Heuristics

    /// Fingerprints (keyed HMACs, `computePasswordHealth`) that appear on
    /// more than one entry: reused passwords, found without decrypting any
    /// here. Empty passwords have no fingerprint.
    private var reusedSet: Set<Data> {
        var counts: [Data: Int] = [:]
        for e in entries {
            if let fp = e.passwordFingerprint { counts[fp, default: 0] += 1 }
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    private var totpCount: Int { entries.filter(\.hasTOTP).count }

    private func issuesFor(_ entry: PasswordEntry) -> [MockPasswordEntry.Issue] {
        var issues: [MockPasswordEntry.Issue] = []
        if entry.passwordIsWeak {
            issues.append(.weak)
        }
        if let fp = entry.passwordFingerprint, reusedSet.contains(fp) {
            issues.append(.reused)
        }
        if !entry.hasTOTP {
            issues.append(.noTOTP)
        }
        return issues
    }

    private struct AttentionTuple {
        let real: PasswordEntry
        let mock: MockPasswordEntry
        let issues: [MockPasswordEntry.Issue]
    }

    private var needsAttention: [AttentionTuple] {
        entries.compactMap { real in
            let issues = issuesFor(real)
            guard !issues.isEmpty else { return nil }
            return AttentionTuple(real: real, mock: PasswordsAdapter.make(real), issues: issues)
        }
    }

    private var recentlyUsed: [(real: PasswordEntry, mock: MockPasswordEntry)] {
        entries
            .filter { $0.lastUsedAt != nil }
            .sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
            .prefix(5)
            .map { ($0, PasswordsAdapter.make($0)) }
    }

    private func projectNames(sharing entryID: String) -> String {
        shares.projects(sharing: entryID)
            .compactMap { store.findRoot($0)?.displayTitle }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .joined(separator: ", ")
    }

    private var sharedWithProjects: [(real: PasswordEntry, mock: MockPasswordEntry)] {
        let ids = shares.sharedEntryIDs
        return entries
            .filter { ids.contains($0.id) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map { ($0, PasswordsAdapter.make($0)) }
    }

    private func issueLabel(_ issue: MockPasswordEntry.Issue) -> String {
        switch issue {
        case .weak: return "weak"
        case .reused: return "reused"
        case .noTOTP: return "no 2FA"
        case .breached: return "breached"
        }
    }

    private func issueColor(_ issue: MockPasswordEntry.Issue) -> Color {
        switch issue {
        case .weak, .breached: return .red
        case .reused, .noTOTP: return .orange
        }
    }

    private func relativeDays(from date: Date) -> String {
        let days = max(0, Int(Date().timeIntervalSince(date) / 86_400))
        if days == 0 { return "today" }
        if days == 1 { return "1d ago" }
        return "\(days)d ago"
    }

    // MARK: - Row chrome

    private func dashboardRow(real: PasswordEntry, mock: MockPasswordEntry, trailing: AnyView) -> some View {
        Button {
            pwSelection.selectedEntryID = real.id
        } label: {
            HStack(spacing: AppShellTokens.paddingS) {
                DomainBadge(domain: mock.domain, color: mock.accent, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(real.title.isEmpty ? "Untitled" : real.title)
                        .scaledFont(.system(size: 12, weight: .semibold))
                    Text(real.username)
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                Spacer()
                trailing
            }
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .overlay(Divider().opacity(0.35), alignment: .bottom)
        }
        .buttonStyle(.plain)
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .scaledFont(.system(size: 11))
            .foregroundStyle(AppShellTokens.secondaryInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppShellTokens.paddingL)
            .padding(.vertical, AppShellTokens.paddingM)
    }

    /// `SectionHeader` over a `Card` body. Matches the pattern used
    /// elsewhere in the detail.
    private func dashboardSection<Content: View>(
        title: String,
        count: Int,
        hint: String?,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            SectionHeader(title: title, count: count, hint: hint)
            Card(content: content)
        }
    }
}
