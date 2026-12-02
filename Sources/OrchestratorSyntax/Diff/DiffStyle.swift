import SwiftUI
import OrchestratorUI

/// How every diff in the app is drawn: one column with removed and added
/// lines interleaved, or base on the left and head on the right. One app
/// preference (`storageKey`), shared by every `DiffView`, so the choice
/// made in one place holds in all of them. `wholeFileKey` is the other
/// shared choice: the changes with 3 lines of context, or the whole file
/// (the caller loads its diff with `FileDiff.wholeFileContext`).
public enum DiffStyle: String, CaseIterable, Sendable {
    case unified
    case split

    public static let storageKey = "diffView.style"
    public static let wholeFileKey = "diffView.wholeFile"

    var label: String {
        switch self {
        case .unified: return "Unified"
        case .split: return "Split"
        }
    }

    var symbol: String {
        switch self {
        case .unified: return "rectangle"
        case .split: return "rectangle.split.2x1"
        }
    }
}

/// A diff pane's header controls: Unified | Split, and Whole file.
/// They write the shared preferences, so every diff follows.
public struct DiffViewControls: View {
    @AppStorage(DiffStyle.storageKey) private var style: DiffStyle = .unified
    @AppStorage(DiffStyle.wholeFileKey) private var wholeFile = false

    public init() {}

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(DiffStyle.allCases, id: \.self) { option in
                button(symbol: option.symbol, isOn: style == option, help: "\(option.label) diff") { style = option }
            }
            Rectangle().fill(AppShellTokens.cardStroke).frame(width: 1, height: 14).padding(.horizontal, 3)
            button(symbol: "arrow.up.and.down.text.horizontal", isOn: wholeFile,
                   help: wholeFile ? "Show only the changes" : "Show the whole file") { wholeFile.toggle() }
        }
    }

    private func button(symbol: String, isOn: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(.system(size: 11, weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? Color.primary : Color.secondary)
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                        .fill(isOn ? Color.accentColor.opacity(0.35) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
