import SwiftUI

/// Full-width warning strip with a leading SF Symbol, a body
/// message, and a trailing CTA label. The whole strip is the button
/// — clicking anywhere fires `action`. Used for "needs attention"
/// affordances like LocalProxyStartChip in `MCPStatusBar`.
///
/// Tint defaults to orange (the warning color) but can be set to red
/// for harder errors.
public struct WarningChip: View {
    let icon: String
    let text: String
    let ctaLabel: String
    let tint: Color
    let help: String?
    let action: () -> Void

    public init(
        icon: String,
        text: String,
        ctaLabel: String,
        tint: Color = .orange,
        help: String? = nil,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.text = text
        self.ctaLabel = ctaLabel
        self.tint = tint
        self.help = help
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: AppShellTokens.paddingS) {
                Image(systemName: icon)
                    .scaledFont(.caption)
                Text(text)
                    .scaledFont(.caption)
                    .lineLimit(1)
                Spacer(minLength: AppShellTokens.paddingXS)
                Text(ctaLabel)
                    .scaledFont(.caption.bold())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, AppShellTokens.paddingS)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: Rectangle())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help ?? "")
    }
}
