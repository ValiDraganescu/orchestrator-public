import SwiftUI

/// Drop-in spacer row for a `List(.sidebar)` that has no `Section`
/// header at the top. Without it, the first row's selection pill
/// paints flush against the list's top divider.
///
/// **Why a real row instead of `.contentMargins`:** the SwiftUI
/// `.contentMargins(.top, _, for: .scrollContent)` modifier shifts
/// the scroll content's offset but row backgrounds still extend to
/// the list's top edge — so the selection pill still kisses the
/// divider. Only a real row with `selectionDisabled()` shifts the
/// row chrome down. `selectionDisabled()` is critical: without it,
/// clicking near the top of the list selects this empty row and
/// clears any previously selected item.
///
/// This was originally inlined in `DesignSidebar.swift`.
public struct ListTopInset: View {
    let height: CGFloat

    public init(height: CGFloat = 8) {
        self.height = height
    }

    public var body: some View {
        Color.clear
            .frame(height: height)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .selectionDisabled()
    }
}
