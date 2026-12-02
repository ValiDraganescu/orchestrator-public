import SwiftUI

/// Compact capsule used as a toolbar control: optional leading view,
/// label, optional trailing chevron, on the system glass button style.
/// Don't put one inside another glass surface (a toolbar item already
/// gets glass from the toolbar).
///
/// Replaces the open-coded pill in `RunConfigToolbar.selectorPill`,
/// `VaultLockPill`, and the spawn-button labels.
///
/// Hosts a closure-based tap action so the pill itself stays a
/// single Button — callers don't have to wrap it externally.
public struct ToolbarPill<Leading: View, Trailing: View>: View {
    let action: () -> Void
    @ViewBuilder var leading: () -> Leading
    let label: String
    let labelFont: AppFont
    let labelColor: Color
    @ViewBuilder var trailing: () -> Trailing
    let help: String?

    public init(
        action: @escaping () -> Void,
        label: String,
        labelFont: AppFont = .system(size: 12, weight: .medium),
        labelColor: Color = .primary,
        help: String? = nil,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.action = action
        self.leading = leading
        self.label = label
        self.labelFont = labelFont
        self.labelColor = labelColor
        self.trailing = trailing
        self.help = help
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: AppShellTokens.paddingM) {
                leading()
                Text(label)
                    .scaledFont(labelFont)
                    .foregroundStyle(labelColor)
                trailing()
            }
            .contentShape(Capsule())
        }
        // The system's Liquid Glass button: a toolbar control.
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .help(help ?? "")
    }
}

public extension ToolbarPill where Leading == EmptyView, Trailing == EmptyView {
    init(
        action: @escaping () -> Void,
        label: String,
        labelFont: AppFont = .system(size: 12, weight: .medium),
        labelColor: Color = .primary,
        help: String? = nil
    ) {
        self.init(
            action: action,
            label: label,
            labelFont: labelFont,
            labelColor: labelColor,
            help: help,
            leading: { EmptyView() },
            trailing: { EmptyView() }
        )
    }
}

public extension ToolbarPill where Trailing == EmptyView {
    init(
        action: @escaping () -> Void,
        label: String,
        labelFont: AppFont = .system(size: 12, weight: .medium),
        labelColor: Color = .primary,
        help: String? = nil,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.init(
            action: action,
            label: label,
            labelFont: labelFont,
            labelColor: labelColor,
            help: help,
            leading: leading,
            trailing: { EmptyView() }
        )
    }
}

public extension ToolbarPill where Leading == EmptyView {
    init(
        action: @escaping () -> Void,
        label: String,
        labelFont: AppFont = .system(size: 12, weight: .medium),
        labelColor: Color = .primary,
        help: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.init(
            action: action,
            label: label,
            labelFont: labelFont,
            labelColor: labelColor,
            help: help,
            leading: { EmptyView() },
            trailing: trailing
        )
    }
}
