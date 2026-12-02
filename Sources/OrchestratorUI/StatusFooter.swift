import SwiftUI

/// Sticky-footer status strip: colored dot, primary label, optional
/// secondary detail, optional trailing action buttons. Used for MCP
/// online indicators, bridge online indicators, and similar
/// always-visible health surfaces at the bottom of a sidebar.
public struct StatusFooter<Actions: View>: View {
    let dotColor: Color
    let label: String
    let detail: String?
    @ViewBuilder var actions: () -> Actions

    public init(
        dotColor: Color,
        label: String,
        detail: String? = nil,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.dotColor = dotColor
        self.label = label
        self.detail = detail
        self.actions = actions
    }

    public var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(label)
                .scaledFont(.system(size: 11, weight: .medium))
            if let detail {
                Text("\u{00B7} \(detail)")
                    .scaledFont(.system(size: 11))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer()
            actions()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, AppShellTokens.paddingS)
        // A platter inside the glass sidebar (not glass: no glass on glass).
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .padding(.horizontal, AppShellTokens.paddingM)
        .padding(.vertical, AppShellTokens.paddingXS)
    }
}

public extension StatusFooter where Actions == EmptyView {
    init(dotColor: Color, label: String, detail: String? = nil) {
        self.init(dotColor: dotColor, label: label, detail: detail, actions: { EmptyView() })
    }
}
