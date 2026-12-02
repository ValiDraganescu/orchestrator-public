import SwiftUI

/// `arrow.clockwise` icon button that spins while `isRefreshing` is
/// true. Drives the same visual that `MCPStatusBar`, the project
/// MCP footer, and the password-vault bridge footer each implement
/// inline.
///
/// Caller owns `isRefreshing` and is responsible for flipping it
/// back to `false` when the underlying probe finishes. (Spinning
/// indefinitely is the caller's bug, not ours.)
public struct RefreshButton: View {
    let isRefreshing: Bool
    let help: String
    let size: CGFloat
    let action: () -> Void

    public init(
        isRefreshing: Bool,
        help: String = "Refresh",
        size: CGFloat = 11,
        action: @escaping () -> Void
    ) {
        self.isRefreshing = isRefreshing
        self.help = help
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .scaledFont(.system(size: size))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                .animation(.linear(duration: 0.6), value: isRefreshing)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
