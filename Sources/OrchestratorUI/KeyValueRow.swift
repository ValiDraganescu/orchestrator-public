import SwiftUI

/// Card body row with a leading SF Symbol, a label-over-value text
/// stack, and a trailing slot for actions. Includes the standard
/// bottom divider so a column of `KeyValueRow`s reads as a single
/// table — match the shape used by `credentialRow`, `attachmentRow`,
/// `historyRow`, and `issueRow` in the password-detail view.
public struct KeyValueRow<Trailing: View>: View {
    let icon: String
    let iconColor: Color
    let label: String
    let value: String
    let valueFont: AppFont
    @ViewBuilder var trailing: () -> Trailing

    public init(
        icon: String,
        iconColor: Color = .secondary,
        label: String,
        value: String,
        valueFont: AppFont = .system(size: 13),
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.label = label
        self.value = value
        self.valueFont = valueFont
        self.trailing = trailing
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .scaledFont(.system(size: 12))
                .foregroundStyle(iconColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .scaledFont(.system(size: 10, weight: .medium))
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(value).scaledFont(valueFont)
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, AppShellTokens.paddingL)
        .padding(.vertical, AppShellTokens.paddingM)
        .overlay(Divider().opacity(0.35), alignment: .bottom)
    }
}

public extension KeyValueRow where Trailing == EmptyView {
    init(
        icon: String,
        iconColor: Color = .secondary,
        label: String,
        value: String,
        valueFont: AppFont = .system(size: 13)
    ) {
        self.init(
            icon: icon,
            iconColor: iconColor,
            label: label,
            value: value,
            valueFont: valueFont,
            trailing: { EmptyView() }
        )
    }
}
