import SwiftUI

/// Fixed-size CTA tile used by `EmptyState.actions` rows: vertical
/// stack of icon + label + optional keyboard-shortcut hint, hosted
/// inside a rounded rect button. Matches the spawn buttons in
/// `EmptyProjectView`.
public struct SpawnTile: View {
    let label: String
    let icon: String
    let shortcut: String?
    let action: () -> Void

    public init(
        label: String,
        icon: String,
        shortcut: String? = nil,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.icon = icon
        self.shortcut = shortcut
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: icon)
                    .scaledFont(.system(size: 18))
                    .foregroundStyle(.primary)
                Text(label)
                    .scaledFont(.system(size: 12, weight: .semibold))
                    .multilineTextAlignment(.center)
                if let shortcut {
                    Text(shortcut)
                        .scaledFont(.system(size: 10, design: .monospaced))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            .frame(width: 160, height: 96)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        // A floating action: the system's interactive glass.
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
