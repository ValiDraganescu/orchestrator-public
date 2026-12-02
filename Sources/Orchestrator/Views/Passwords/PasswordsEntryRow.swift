import SwiftUI
import OrchestratorUI

// MARK: - Entry list row
//
// Performance: the row body is intentionally trivial. We previously
// had `@State hovered` + `.onHover { ... }`, which installs an AppKit
// tracking area per row. At 800 entries that's 800 tracking areas
// rebuilt on every scope flip, and NSTableView's diff balloons to
// 2.5s+ with a reentrancy warning. The visible cost: every quick
// action button (`Button { } label: { ... }`) and the outer `Button`
// each spin up their own button style + label hierarchy, so the row
// also paid for ~5 buttons × 823 rows during diff.
//
// Fix: drop hover state entirely. Quick actions appear only on the
// SELECTED row (the standard Finder/Mail pattern), so at most one
// row pays for those Buttons. The unselected rows are now a plain
// HStack + Text + Image — cheap enough that NSTableView's row
// recycling can actually keep up.

struct PasswordEntryRow: View {
    let entry: MockPasswordEntry
    /// Shared with at least one project (`VaultShares`).
    let shared: Bool
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            DomainBadge(domain: entry.domain, color: entry.accent, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: AppShellTokens.paddingS) {
                    Text(entry.title)
                        .scaledFont(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isSelected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                        .lineLimit(1)
                    if shared {
                        Image(systemName: "folder.badge.person.crop")
                            .scaledFont(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .help("Shared with projects")
                    }
                    if entry.hasTOTP {
                        Image(systemName: "lock.shield")
                            .scaledFont(.system(size: 9))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                            .help("Has TOTP")
                    }
                }
                Text(entry.username)
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: AppShellTokens.paddingXS)
            if isSelected {
                quickActions
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, AppShellTokens.paddingS)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1, style: .continuous)
                .fill(isSelected ? Color.accentColor : Color.clear)
                .padding(.horizontal, AppShellTokens.paddingXS)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    private var quickActions: some View {
        HStack(spacing: 2) {
            quickButton("at", help: "Copy username")
            quickButton("key", help: "Copy password")
            if entry.hasTOTP {
                quickButton("number", help: "Copy TOTP")
            }
            quickButton("safari", help: "Open URL")
        }
    }

    private func quickButton(_ icon: String, help: String) -> some View {
        Button { } label: {
            Image(systemName: icon)
                .scaledFont(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall, style: .continuous)
                        .fill(Color.primary.opacity(0.15))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Domain badge

/// Thin wrapper that derives the badge letter from a domain string;
/// the chrome itself is `LetterBadge`.
struct DomainBadge: View {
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

/// TOTP countdown ring rendered next to the one-time code.
struct TOTPProgress: View {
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
