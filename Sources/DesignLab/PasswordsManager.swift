import SwiftUI
import OrchestratorUI

// MARK: - Mock model

/// Selection in the Passwords tab's left sidebar. Drives both the
/// entry list (middle column) and the detail / dashboard (right
/// column).
enum VaultSidebarSelection: Hashable {
    case all
    case favorites
    case recentlyUsed
    case tag(MockTag.ID)
    case sharedWithOrchestrator
}

struct MockTag: Identifiable, Hashable {
    let id: String
    let name: String
    let color: Color
    let count: Int
}

struct MockPasswordEntry: Identifiable, Hashable {
    let id: String
    let title: String
    let username: String
    let url: String
    let domain: String
    /// Letter badge color, derived from domain so similar entries
    /// cluster visually (e.g. multiple AWS accounts).
    let accent: Color
    let hasTOTP: Bool
    let strength: Strength
    let tags: [String]
    let sharedWithOrchestrator: Bool
    let updatedDaysAgo: Int
    let issues: [Issue]
    let attachmentCount: Int
    let notes: String?

    enum Strength: String { case strong, medium, weak }
    enum Issue: Hashable {
        case weak
        case reused
        case noTOTP
        case breached
    }
}

enum PasswordVaultMock {
    static let tags: [MockTag] = [
        MockTag(id: "personal", name: "Personal", color: .blue, count: 14),
        MockTag(id: "work", name: "Work", color: .orange, count: 21),
        MockTag(id: "servers", name: "Servers", color: .teal, count: 6),
        MockTag(id: "banking", name: "Banking", color: .green, count: 5),
        MockTag(id: "social", name: "Social", color: .pink, count: 9)
    ]

    static let entries: [MockPasswordEntry] = [
        MockPasswordEntry(id: "github", title: "GitHub", username: "valentindraganescu", url: "https://github.com/login", domain: "github.com", accent: Color(red: 0.16, green: 0.16, blue: 0.18), hasTOTP: true, strength: .strong, tags: ["work"], sharedWithOrchestrator: true, updatedDaysAgo: 12, issues: [], attachmentCount: 0, notes: "Org owner; 2FA via TOTP."),
        MockPasswordEntry(id: "aws-prod", title: "AWS \u{00B7} prod", username: "vali@example.com", url: "https://signin.aws.amazon.com", domain: "aws.amazon.com", accent: Color(red: 0.95, green: 0.55, blue: 0.05), hasTOTP: true, strength: .strong, tags: ["work", "servers"], sharedWithOrchestrator: false, updatedDaysAgo: 2, issues: [], attachmentCount: 1, notes: "Root account. MFA required for all sign-ins."),
        MockPasswordEntry(id: "aws-staging", title: "AWS \u{00B7} staging", username: "vali@example.com", url: "https://signin.aws.amazon.com", domain: "aws.amazon.com", accent: Color(red: 0.95, green: 0.55, blue: 0.05), hasTOTP: true, strength: .strong, tags: ["work", "servers"], sharedWithOrchestrator: true, updatedDaysAgo: 31, issues: [], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "linear", title: "Linear", username: "vali@example.com", url: "https://linear.app", domain: "linear.app", accent: Color(red: 0.36, green: 0.40, blue: 0.95), hasTOTP: false, strength: .medium, tags: ["work"], sharedWithOrchestrator: false, updatedDaysAgo: 90, issues: [.noTOTP], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "stripe", title: "Stripe", username: "billing@example.com", url: "https://dashboard.stripe.com", domain: "stripe.com", accent: Color(red: 0.40, green: 0.30, blue: 0.95), hasTOTP: true, strength: .strong, tags: ["work", "banking"], sharedWithOrchestrator: false, updatedDaysAgo: 7, issues: [], attachmentCount: 2, notes: "API keys live in attachments."),
        MockPasswordEntry(id: "openai", title: "OpenAI Platform", username: "vali@example.com", url: "https://platform.openai.com", domain: "openai.com", accent: Color(red: 0.10, green: 0.65, blue: 0.55), hasTOTP: true, strength: .strong, tags: ["work"], sharedWithOrchestrator: true, updatedDaysAgo: 18, issues: [], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "anthropic", title: "Anthropic Console", username: "vali@example.com", url: "https://console.anthropic.com", domain: "anthropic.com", accent: Color(red: 0.85, green: 0.50, blue: 0.30), hasTOTP: true, strength: .strong, tags: ["work"], sharedWithOrchestrator: true, updatedDaysAgo: 4, issues: [], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "vercel", title: "Vercel", username: "vali@example.com", url: "https://vercel.com", domain: "vercel.com", accent: Color(red: 0.10, green: 0.10, blue: 0.10), hasTOTP: false, strength: .strong, tags: ["work", "servers"], sharedWithOrchestrator: true, updatedDaysAgo: 21, issues: [.noTOTP], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "twitter", title: "X (Twitter)", username: "@valentin", url: "https://x.com", domain: "x.com", accent: Color(red: 0.10, green: 0.10, blue: 0.10), hasTOTP: false, strength: .weak, tags: ["personal", "social"], sharedWithOrchestrator: false, updatedDaysAgo: 412, issues: [.weak, .noTOTP, .breached], attachmentCount: 0, notes: "Migrate to a stronger password."),
        MockPasswordEntry(id: "hetzner", title: "Hetzner Cloud", username: "vali@example.com", url: "https://accounts.hetzner.com", domain: "hetzner.com", accent: Color(red: 0.85, green: 0.10, blue: 0.10), hasTOTP: true, strength: .strong, tags: ["servers"], sharedWithOrchestrator: true, updatedDaysAgo: 14, issues: [], attachmentCount: 1, notes: nil),
        MockPasswordEntry(id: "wise", title: "Wise", username: "vali@example.com", url: "https://wise.com", domain: "wise.com", accent: Color(red: 0.10, green: 0.85, blue: 0.55), hasTOTP: true, strength: .strong, tags: ["banking", "personal"], sharedWithOrchestrator: false, updatedDaysAgo: 5, issues: [], attachmentCount: 0, notes: nil),
        MockPasswordEntry(id: "revolut-old", title: "Revolut (old)", username: "vali@example.com", url: "https://revolut.com", domain: "revolut.com", accent: Color(red: 0.10, green: 0.10, blue: 0.10), hasTOTP: false, strength: .medium, tags: ["banking", "personal"], sharedWithOrchestrator: false, updatedDaysAgo: 220, issues: [.reused, .noTOTP], attachmentCount: 0, notes: "Reused with old email account.")
    ]

    static var recentlyUsedIDs: [MockPasswordEntry.ID] {
        ["aws-prod", "anthropic", "stripe", "github", "wise"]
    }

    static var favoriteIDs: [MockPasswordEntry.ID] {
        ["github", "anthropic", "stripe", "aws-prod"]
    }
}

// MARK: - Sidebar

struct PasswordsSidebar: View {
    @EnvironmentObject private var state: DesignLabState
    @State private var vaultExpanded = true
    @State private var sharedExpanded = true
    @State private var tagsExpanded = true
    @State private var bridgeRefreshing = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: AppShellTokens.paddingM)
                    SidebarSection(title: "Vault", style: .live, isExpanded: $vaultExpanded) {
                        overviewRow(.all, icon: .symbol("tray.full"), label: "All Items", count: PasswordVaultMock.entries.count)
                        overviewRow(.favorites, icon: .symbolTinted(name: "star.fill", color: .yellow), label: "Favorites", count: PasswordVaultMock.favoriteIDs.count)
                        overviewRow(.recentlyUsed, icon: .symbol("clock.arrow.circlepath"), label: "Recently Used", count: PasswordVaultMock.recentlyUsedIDs.count)
                    }
                    Spacer(minLength: AppShellTokens.paddingXL)
                    SidebarSection(title: "Shared", style: .live, isExpanded: $sharedExpanded) {
                        sharedRow
                    }
                    Spacer(minLength: AppShellTokens.paddingXL)
                    SidebarSection(title: "Tags", style: .live, isExpanded: $tagsExpanded) {
                        ForEach(PasswordVaultMock.tags) { tag in
                            tagRow(tag)
                        }
                        newTagRow
                    }
                    Spacer(minLength: AppShellTokens.paddingXXL)
                }
            }
            Divider()
            StatusFooter(
                dotColor: AppShellTokens.successDot,
                label: "Bridge online",
                detail: "extension reachable"
            ) {
                RefreshButton(isRefreshing: bridgeRefreshing, help: "Re-probe extension bridge") {
                    bridgeRefreshing = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { bridgeRefreshing = false }
                }
            }
        }
    }

    private func overviewRow(
        _ item: VaultSidebarSelection,
        icon: SidebarRowIcon,
        label: String,
        count: Int
    ) -> some View {
        let isSelected = state.vaultSelection == item
        return SidebarRow(
            id: item,
            isSelected: isSelected,
            label: label,
            icon: icon,
            onTap: {
                state.vaultSelection = item
                state.selectedEntryID = nil
            },
            trailing: { SidebarRowCount(count: count, isSelected: isSelected) }
        )
    }

    /// "Shared with Orchestrator" is a system tag — sparkle-in-accent
    /// square icon and a help string that explains the MCP role.
    private var sharedRow: some View {
        let sharedCount = PasswordVaultMock.entries.filter(\.sharedWithOrchestrator).count
        let isSelected = state.vaultSelection == .sharedWithOrchestrator
        return SidebarRow(
            id: VaultSidebarSelection.sharedWithOrchestrator,
            isSelected: isSelected,
            label: "Shared with Orchestrator",
            icon: .custom(AnyView(
                ZStack {
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall, style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                    Image(systemName: "sparkle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 18, height: 18)
            )),
            onTap: {
                state.vaultSelection = .sharedWithOrchestrator
                state.selectedEntryID = nil
            },
            trailing: {
                SidebarRowCount(count: sharedCount, isSelected: isSelected)
                    .help("Credentials these agents can read via MCP")
            }
        )
    }

    private func tagRow(_ tag: MockTag) -> some View {
        let item = VaultSidebarSelection.tag(tag.id)
        let isSelected = state.vaultSelection == item
        return SidebarRow(
            id: item,
            isSelected: isSelected,
            label: tag.name,
            icon: .colorDot(tag.color),
            onTap: {
                state.vaultSelection = item
                state.selectedEntryID = nil
            },
            trailing: { SidebarRowCount(count: tag.count, isSelected: isSelected) }
        )
    }

    private var newTagRow: some View {
        Button {
            // mock — would open a New Tag sheet
        } label: {
            HStack(spacing: AppShellTokens.paddingM) {
                Image(systemName: "plus")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                Text("New Tag\u{2026}")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, AppShellTokens.paddingXS)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Detail

struct PasswordsDetail: View {
    @EnvironmentObject private var state: DesignLabState

    var body: some View {
        HStack(spacing: 0) {
            entryList
                .frame(width: 320)
                .background(AppShellTokens.panelBackground, in: Rectangle())
            Divider()
            rightPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppShellTokens.contentBackground, in: Rectangle())
        }
    }

    private var entryList: some View {
        VStack(spacing: 0) {
            SearchBar(text: $state.passwordSearch)
                .padding(.horizontal, 10)
                .padding(.vertical, AppShellTokens.paddingS)
            Divider()
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(filteredEntries) { entry in
                        EntryRow(
                            entry: entry,
                            isSelected: state.selectedEntryID == entry.id,
                            onSelect: { state.selectedEntryID = entry.id }
                        )
                    }
                    if filteredEntries.isEmpty {
                        EmptyState(
                            icon: "magnifyingglass",
                            iconSize: 22,
                            iconColor: Color.secondary.opacity(0.5),
                            title: "No matching entries"
                        )
                        .padding(.vertical, AppShellTokens.paddingXL)
                    }
                }
                .padding(.vertical, AppShellTokens.paddingS)
            }
        }
    }

    private var filteredEntries: [MockPasswordEntry] {
        let base: [MockPasswordEntry] = {
            switch state.vaultSelection {
            case .all: return PasswordVaultMock.entries
            case .favorites:
                return PasswordVaultMock.entries.filter { PasswordVaultMock.favoriteIDs.contains($0.id) }
            case .recentlyUsed:
                let ids = PasswordVaultMock.recentlyUsedIDs
                return ids.compactMap { id in PasswordVaultMock.entries.first { $0.id == id } }
            case .tag(let tagID):
                return PasswordVaultMock.entries.filter { $0.tags.contains(tagID) }
            case .sharedWithOrchestrator:
                return PasswordVaultMock.entries.filter(\.sharedWithOrchestrator)
            }
        }()
        let q = state.passwordSearch.lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { e in
            e.title.lowercased().contains(q) ||
            e.username.lowercased().contains(q) ||
            e.domain.lowercased().contains(q)
        }
    }

    @ViewBuilder
    private var rightPane: some View {
        if let id = state.selectedEntryID, let entry = PasswordVaultMock.entries.first(where: { $0.id == id }) {
            EntryDetailView(entry: entry)
        } else {
            switch state.vaultSelection {
            case .all:
                VaultDashboardView()
            case .favorites, .recentlyUsed, .tag, .sharedWithOrchestrator:
                EmptyState(
                    icon: "rectangle.dashed.and.paperclip",
                    title: "Pick an entry",
                    message: "Choose a credential from \(scopeLabel) in the list to view its details."
                )
            }
        }
    }

    private var scopeLabel: String {
        switch state.vaultSelection {
        case .all: return "All Items"
        case .favorites: return "Favorites"
        case .recentlyUsed: return "Recently Used"
        case .sharedWithOrchestrator: return "Shared with Orchestrator"
        case .tag(let id):
            return PasswordVaultMock.tags.first { $0.id == id }?.name ?? "Tag"
        }
    }
}

// MARK: - Entry list row

private struct EntryRow: View {
    let entry: MockPasswordEntry
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                DomainBadge(domain: entry.domain, color: entry.accent, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: AppShellTokens.paddingS) {
                        Text(entry.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isSelected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                            .lineLimit(1)
                        if entry.sharedWithOrchestrator {
                            Image(systemName: "sparkle")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .help("Shared with Orchestrator")
                        }
                        if entry.hasTOTP {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 9))
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                                .help("Has TOTP")
                        }
                    }
                    Text(entry.username)
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: AppShellTokens.paddingXS)
                quickActions
            }
            .padding(.horizontal, 10)
            .padding(.vertical, AppShellTokens.paddingS)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1, style: .continuous)
                    .fill(isSelected ? Color.accentColor : (hovered ? Color.primary.opacity(0.05) : Color.clear))
                    .padding(.horizontal, AppShellTokens.paddingXS)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    private var quickActions: some View {
        HStack(spacing: 2) {
            if hovered || isSelected {
                quickButton("at", help: "Copy username")
                quickButton("key", help: "Copy password")
                if entry.hasTOTP {
                    quickButton("number", help: "Copy TOTP")
                }
                quickButton("safari", help: "Open URL")
            }
        }
    }

    private func quickButton(_ icon: String, help: String) -> some View {
        Button { } label: {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isSelected ? Color.white.opacity(0.9) : .secondary)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall, style: .continuous)
                        .fill(isSelected ? Color.white.opacity(0.15) : Color.primary.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Domain badge

/// Thin wrapper that derives the badge letter from a domain string;
/// the chrome itself is `LetterBadge`.
private struct DomainBadge: View {
    let domain: String
    let color: Color
    let size: CGFloat

    init(domain: String, color: Color, size: CGFloat = 28) {
        self.domain = domain
        self.color = color
        self.size = size
    }

    var body: some View {
        LetterBadge(
            letter: String(domain.prefix(1)).uppercased(),
            color: color,
            size: size
        )
    }
}

// MARK: - Entry detail

private struct EntryDetailView: View {
    let entry: MockPasswordEntry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXXL) {
                header
                Card(title: "Credentials") {
                    credentialRow(label: "Username", value: entry.username, icon: "at", secret: false)
                    credentialRow(label: "Password", value: "\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}", icon: "key", secret: true)
                    if entry.hasTOTP {
                        credentialRow(
                            label: "One-time code",
                            value: "428 901",
                            icon: "number",
                            secret: false,
                            trailing: AnyView(TOTPProgress(progress: 0.65))
                        )
                    }
                }
                Card(title: "Tags") {
                    HStack(spacing: AppShellTokens.paddingS) {
                        ForEach(entry.tags, id: \.self) { tagID in
                            if let tag = PasswordVaultMock.tags.first(where: { $0.id == tagID }) {
                                Chip(label: tag.name, color: tag.color, icon: nil)
                            }
                        }
                        if entry.sharedWithOrchestrator {
                            Chip(label: "Shared with Orchestrator", color: .accentColor, icon: "sparkle")
                        }
                        Button { } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(AppShellTokens.paddingL)
                }
                if !entry.issues.isEmpty {
                    Card(title: "Security issues") {
                        ForEach(entry.issues, id: \.self) { issue in
                            issueRow(issue)
                        }
                    }
                }
                if entry.attachmentCount > 0 {
                    Card(title: "Attachments") {
                        ForEach(0..<entry.attachmentCount, id: \.self) { i in
                            attachmentRow("api-key-\(i + 1).txt", size: "1.2 KB")
                        }
                    }
                }
                Card(title: "Password history") {
                    historyRow("Current", date: "Updated \(entry.updatedDaysAgo)d ago", active: true)
                    historyRow("Previous", date: "92d ago", active: false)
                    historyRow("Initial", date: "412d ago", active: false)
                }
                if let notes = entry.notes {
                    Card(title: "Notes") {
                        Text(notes)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(AppShellTokens.paddingL)
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(AppShellTokens.paddingXXL)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            DomainBadge(domain: entry.domain, color: entry.accent, size: 44)
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
                HStack(spacing: AppShellTokens.paddingM) {
                    Text(entry.title).font(.title2).bold()
                    Chip(label: strengthLabel, color: strengthColor)
                    if entry.sharedWithOrchestrator {
                        Chip(label: "Shared with Orchestrator", color: .accentColor, icon: "sparkle")
                    }
                }
                Text(entry.url)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: AppShellTokens.paddingS) {
                FilledIconButton(symbol: "pencil", help: "Edit") { }
                FilledIconButton(symbol: "square.and.arrow.up", help: "Share") { }
                FilledIconButton(symbol: "trash", help: "Delete", tint: .red) { }
            }
        }
    }

    private var strengthLabel: String {
        switch entry.strength {
        case .strong: return "Strong"
        case .medium: return "Medium"
        case .weak: return "Weak"
        }
    }

    private var strengthColor: Color {
        switch entry.strength {
        case .strong: return .green
        case .medium: return .yellow
        case .weak: return .red
        }
    }

    private func credentialRow(
        label: String,
        value: String,
        icon: String,
        secret: Bool,
        trailing: AnyView? = nil
    ) -> some View {
        KeyValueRow(
            icon: icon,
            label: label,
            value: value,
            valueFont: .system(size: 13, design: secret ? .monospaced : .default)
        ) {
            if let trailing { trailing }
            IconButton(symbol: "doc.on.doc", help: "Copy", hitZone: 26) { }
        }
    }

    private func issueRow(_ issue: MockPasswordEntry.Issue) -> some View {
        let (label, detail, icon, color): (String, String, String, Color) = {
            switch issue {
            case .weak: return ("Weak password", "Less than 32 bits of entropy.", "exclamationmark.shield", .red)
            case .reused: return ("Reused", "This password is used on 2 other entries.", "arrow.triangle.2.circlepath", .orange)
            case .noTOTP: return ("No 2FA", "This site supports TOTP \u{2014} consider enabling.", "lock.open", .orange)
            case .breached: return ("Breached", "Appeared in a known credential dump.", "flame", .red)
            }
        }()
        return HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .overlay(Divider().opacity(0.35), alignment: .bottom)
    }

    private func attachmentRow(_ name: String, size: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc").foregroundStyle(.secondary).frame(width: 18)
            Text(name).font(.system(size: 12, design: .monospaced))
            Spacer()
            Text(size).font(.system(size: 11)).foregroundStyle(.secondary)
            IconButton(symbol: "arrow.down.circle") { }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .overlay(Divider().opacity(0.35), alignment: .bottom)
    }

    private func historyRow(_ label: String, date: String, active: Bool) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(active ? Color.accentColor : Color.secondary.opacity(0.4))
                .frame(width: 7, height: 7)
            Text(label).font(.system(size: 12, weight: active ? .semibold : .regular))
            Spacer()
            Text(date).font(.system(size: 11)).foregroundStyle(.secondary)
            if !active {
                IconButton(symbol: "eye", help: "View previous value") { }
            }
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .overlay(Divider().opacity(0.35), alignment: .bottom)
    }
}

/// TOTP countdown ring rendered next to the one-time code.
private struct TOTPProgress: View {
    let progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2).frame(width: 18, height: 18)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 18, height: 18)
        }
    }
}

// MARK: - Vault dashboard

private struct VaultDashboardView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Vault overview").font(.title2).bold()
                statRow
                dashboardSection(
                    title: "Needs attention",
                    count: issuesEntries.count,
                    hint: nil
                ) {
                    ForEach(issuesEntries) { entry in
                        dashboardRow(entry: entry, trailing: AnyView(
                            HStack(spacing: AppShellTokens.paddingXS) {
                                ForEach(entry.issues, id: \.self) { issue in
                                    Chip(label: issueLabel(issue), color: issueColor(issue), size: .compact)
                                }
                            }
                        ))
                    }
                }
                dashboardSection(
                    title: "Recently used",
                    count: PasswordVaultMock.recentlyUsedIDs.count,
                    hint: nil
                ) {
                    ForEach(PasswordVaultMock.recentlyUsedIDs, id: \.self) { id in
                        if let entry = PasswordVaultMock.entries.first(where: { $0.id == id }) {
                            dashboardRow(entry: entry, trailing: AnyView(
                                Text("\(entry.updatedDaysAgo)d ago")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            ))
                        }
                    }
                }
                dashboardSection(
                    title: "Shared with Orchestrator",
                    count: PasswordVaultMock.entries.filter(\.sharedWithOrchestrator).count,
                    hint: "Credentials Orchestrator agents can read via MCP. Revoke any time."
                ) {
                    ForEach(PasswordVaultMock.entries.filter(\.sharedWithOrchestrator)) { entry in
                        dashboardRow(entry: entry, trailing: AnyView(
                            Button { } label: {
                                Text("Revoke").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        ))
                    }
                }
            }
            .frame(maxWidth: 880, alignment: .leading)
            .padding(AppShellTokens.paddingXXL)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var statRow: some View {
        HStack(spacing: AppShellTokens.paddingL) {
            StatCard(label: "Entries", value: "\(PasswordVaultMock.entries.count)", icon: "key.horizontal", color: .blue)
            StatCard(label: "Shared with Orchestrator", value: "\(PasswordVaultMock.entries.filter(\.sharedWithOrchestrator).count)", icon: "sparkle", color: .accentColor)
            StatCard(label: "With 2FA", value: "\(PasswordVaultMock.entries.filter(\.hasTOTP).count)", icon: "lock.shield", color: .green)
            StatCard(label: "Issues found", value: "\(PasswordVaultMock.entries.flatMap(\.issues).count)", icon: "exclamationmark.shield", color: .orange)
        }
    }

    private var issuesEntries: [MockPasswordEntry] {
        PasswordVaultMock.entries.filter { !$0.issues.isEmpty }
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

    private func dashboardRow(entry: MockPasswordEntry, trailing: AnyView) -> some View {
        HStack(spacing: 10) {
            DomainBadge(domain: entry.domain, color: entry.accent, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).font(.system(size: 12, weight: .semibold))
                Text(entry.username).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, 7)
        .overlay(Divider().opacity(0.35), alignment: .bottom)
    }

    /// Dashboard section = `SectionHeader` over a `Card` body.
    /// SectionHeader handles the title/count/hint chrome; Card
    /// handles the rounded panel that wraps the rows.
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

// MARK: - Toolbar lock pill

struct VaultLockPill: View {
    @EnvironmentObject private var state: DesignLabState

    var body: some View {
        ToolbarPill(
            action: { state.autoLockRemaining = 0 },
            label: "Unlocked",
            help: "Click to lock vault now",
            leading: {
                Image(systemName: "lock.open.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.green)
            },
            trailing: {
                Text("\u{00B7}")
                    .foregroundStyle(.secondary)
                Text(formatted(state.autoLockRemaining))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        )
        // Symmetric 12pt padding inside the macOS toolbar pill so our
        // content clears its outer rounded edge.
        .padding(.horizontal, AppShellTokens.paddingL)
        .onAppear(perform: startTick)
    }

    private func formatted(_ s: Int) -> String {
        let m = s / 60, r = s % 60
        return String(format: "%d:%02d", m, r)
    }

    private func startTick() {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            DispatchQueue.main.async {
                if state.autoLockRemaining > 0 { state.autoLockRemaining -= 1 }
            }
        }
    }
}
