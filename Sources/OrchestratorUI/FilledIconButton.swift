import SwiftUI

/// Round Liquid Glass icon button (`.buttonStyle(.glass)`).
/// Sits in a middle ground between `IconButton` (bare symbol, no
/// chrome) and a system `.bordered` button (more visual weight).
///
/// Used for "secondary actions on a detail header" patterns —
/// `Edit / Share / Delete` next to a record title, where the chrome
/// makes the buttons feel like targets without competing with the
/// title for attention.
///
/// Glass is chrome: keep these on a header, not inside another glass
/// surface.
public struct FilledIconButton: View {
    let symbol: String
    let help: String?
    let size: CGFloat
    let symbolSize: CGFloat
    let tint: Color?
    let action: () -> Void

    public init(
        symbol: String,
        help: String? = nil,
        size: CGFloat = 28,
        symbolSize: CGFloat = 12,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.help = help
        self.size = size
        self.symbolSize = symbolSize
        self.tint = tint
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: symbolSize))
                .foregroundStyle(tint ?? .secondary)
                .frame(width: size - 8, height: size - 8)
        }
        // The system's Liquid Glass button, round.
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help(help ?? "")
    }
}
