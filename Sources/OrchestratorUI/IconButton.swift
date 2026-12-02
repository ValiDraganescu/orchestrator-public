import SwiftUI

/// Bare SF-Symbol icon button used pervasively for inline actions
/// (refresh, dismiss, copy, reveal). Replaces the open-coded
/// `Button { ... } label: { Image(systemName: ...) ... }
/// .buttonStyle(.plain)` pattern that shows up dozens of times.
///
/// Stateless. Caller supplies the symbol, optional help string, and
/// the action. Visual matches the existing call sites: secondary
/// foreground, tappable square hit zone, plain button style.
public struct IconButton: View {
    let symbol: String
    let help: String?
    let size: CGFloat
    let weight: Font.Weight
    let tint: Color?
    let hitZone: CGFloat
    let action: () -> Void

    public init(
        symbol: String,
        help: String? = nil,
        size: CGFloat = 11,
        weight: Font.Weight = .regular,
        tint: Color? = nil,
        hitZone: CGFloat = 22,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.help = help
        self.size = size
        self.weight = weight
        self.tint = tint
        self.hitZone = hitZone
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: size, weight: weight))
                .foregroundStyle(tint ?? .secondary)
                .frame(width: hitZone, height: hitZone)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help ?? "")
    }
}
