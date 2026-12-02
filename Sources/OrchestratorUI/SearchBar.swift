import SwiftUI

/// Search field with a leading magnifying glass and a trailing clear
/// button that appears when the bound text is non-empty.
///
/// Stateless — `text` is the source of truth. Style matches the
/// inlined search bars across the prototypes (rounded fill at
/// `AppShellTokens.radiusSmall`, primary-opacity-0.05 background).
public struct SearchBar: View {
    let placeholder: String
    @Binding var text: String

    public init(placeholder: String = "Search\u{2026}", text: Binding<String>) {
        self.placeholder = placeholder
        self._text = text
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .scaledFont(.system(size: 12))
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        // Usually inside a glass sidebar: a capsule platter, not glass.
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }
}
