import SwiftUI

/// Visual style for a `SidebarSection` header. The two styles
/// correspond to the **Live** zone (top of the sidebar; expanded by
/// default; secondary foreground) vs. the **authoring** zone (bottom;
/// collapsed by default; tertiary foreground).
public enum SidebarSectionStyle: Sendable {
    /// Bright header used for high-cadence runtime sections
    /// (Terminals, Team, Runs).
    case live
    /// Muted header for low-cadence authoring sections (PRDs, Agents,
    /// Commands).
    case library
}

/// Disclosure section: clickable header with chevron, optional icon
/// and count, optional trailing slot, content shown only while
/// expanded. The caller owns expansion state via `isExpanded`.
public struct SidebarSection<Content: View, Trailing: View>: View {
    let title: String
    let icon: String?
    let style: SidebarSectionStyle
    @Binding var isExpanded: Bool
    let count: Int?
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    public init(
        title: String,
        icon: String? = nil,
        style: SidebarSectionStyle = .live,
        isExpanded: Binding<Bool>,
        count: Int? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.style = style
        self._isExpanded = isExpanded
        self.count = count
        self.trailing = trailing
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: AppShellTokens.paddingS) {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: AppShellTokens.paddingS) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .scaledFont(.system(size: 9, weight: .semibold))
                            .foregroundStyle(chevronStyle)
                        if let icon {
                            Image(systemName: icon)
                                .scaledFont(.system(size: 10))
                                .foregroundStyle(textStyle)
                        }
                        Text(title)
                            .scaledFont(titleFont)
                            .foregroundStyle(textStyle)
                        Spacer()
                        if let count {
                            Text("\(count)")
                                .scaledFont(.system(size: 10))
                                .foregroundStyle(textStyle)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                trailing()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            if isExpanded { content() }
        }
    }

    private var titleFont: AppFont {
        switch style {
        case .live: return .system(size: 11, weight: .medium)
        case .library: return .system(size: 11)
        }
    }

    private var textStyle: HierarchicalShapeStyle {
        switch style {
        case .live: return .secondary
        case .library: return .tertiary
        }
    }

    private var chevronStyle: HierarchicalShapeStyle {
        switch style {
        case .live: return .secondary
        case .library: return .tertiary
        }
    }
}

public extension SidebarSection where Trailing == EmptyView {
    init(
        title: String,
        icon: String? = nil,
        style: SidebarSectionStyle = .live,
        isExpanded: Binding<Bool>,
        count: Int? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title: title,
            icon: icon,
            style: style,
            isExpanded: isExpanded,
            count: count,
            trailing: { EmptyView() },
            content: content
        )
    }
}
