import SwiftUI

/// Headline for a titled section in a dashboard. NOT the sidebar
/// section disclosure — that's `SidebarSection`. This one renders
/// the title at `.headline`, with an optional capsule count badge
/// and an optional hint subtitle underneath.
public struct SectionHeader<Trailing: View>: View {
    let title: String
    let count: Int?
    let hint: String?
    @ViewBuilder var trailing: () -> Trailing

    public init(
        title: String,
        count: Int? = nil,
        hint: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.count = count
        self.hint = hint
        self.trailing = trailing
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            HStack(spacing: AppShellTokens.paddingM) {
                Text(title).scaledFont(.headline)
                if let count {
                    Text("\(count)")
                        .scaledFont(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.2)))
                }
                Spacer()
                trailing()
            }
            if let hint {
                Text(hint).scaledFont(.callout).foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
    }
}

public extension SectionHeader where Trailing == EmptyView {
    init(title: String, count: Int? = nil, hint: String? = nil) {
        self.init(title: title, count: count, hint: hint, trailing: { EmptyView() })
    }
}
