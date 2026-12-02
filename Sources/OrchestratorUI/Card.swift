import SwiftUI

/// Rounded panel container, optionally titled. The title (when set)
/// renders **above** the rounded rect at `.headline.secondary`, with
/// the optional `accessory` view trailing the title.
///
/// `Card` does NOT add dividers between its child rows automatically
/// — many card bodies don't want them (notes, tag clouds, attachment
/// pickers). Child rows that should be separated supply their own
/// `.overlay(Divider().opacity(0.35), alignment: .bottom)`.
public struct Card<Content: View>: View {
    let title: String?
    let accessory: AnyView?
    @ViewBuilder var content: () -> Content

    public init(
        title: String? = nil,
        accessory: AnyView? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.accessory = accessory
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            if let title {
                HStack {
                    Text(title)
                        .scaledFont(.headline)
                        .foregroundStyle(AppShellTokens.secondaryInk)
                    Spacer()
                    if let accessory { accessory }
                }
            }
            VStack(spacing: 0) { content() }
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                        .fill(AppShellTokens.panelBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                        .stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth)
                )
        }
    }
}
