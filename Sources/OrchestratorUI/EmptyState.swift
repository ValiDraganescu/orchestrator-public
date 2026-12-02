import SwiftUI

/// Centered "no selection" / "first run" placeholder: large icon,
/// headline, optional body copy, optional row of CTA buttons.
public struct EmptyState<Actions: View>: View {
    let icon: String
    let iconSize: CGFloat
    let iconColor: Color
    let title: String
    let message: String?
    @ViewBuilder var actions: () -> Actions

    public init(
        icon: String,
        iconSize: CGFloat = 42,
        iconColor: Color = .secondary,
        title: String,
        message: String? = nil,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.icon = icon
        self.iconSize = iconSize
        self.iconColor = iconColor
        self.title = title
        self.message = message
        self.actions = actions
    }

    public var body: some View {
        VStack(spacing: AppShellTokens.paddingXXL) {
            VStack(spacing: AppShellTokens.paddingM) {
                Image(systemName: icon)
                    .scaledFont(.system(size: iconSize))
                    .foregroundStyle(iconColor)
                Text(title)
                    .scaledFont(.title3.weight(.semibold))
                if let message {
                    Text(message)
                        .scaledFont(.callout)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
            }
            actions()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppShellTokens.paddingXXL)
    }
}

public extension EmptyState where Actions == EmptyView {
    init(
        icon: String,
        iconSize: CGFloat = 42,
        iconColor: Color = .secondary,
        title: String,
        message: String? = nil
    ) {
        self.init(
            icon: icon,
            iconSize: iconSize,
            iconColor: iconColor,
            title: title,
            message: message,
            actions: { EmptyView() }
        )
    }
}
