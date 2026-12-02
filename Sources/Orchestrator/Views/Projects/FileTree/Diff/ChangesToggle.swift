import SwiftUI
import OrchestratorUI

/// The file viewer header's Changes toggle: the file's unified diff against
/// the last commit instead of the editor. Shows the line counts; lit while on.
struct ChangesToggle: View {
    let isOn: Bool
    let added: Int
    let removed: Int
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 4) {
                Image(systemName: "plus.forwardslash.minus")
                    .scaledFont(.system(size: 11, weight: isOn ? .semibold : .regular))
                    .foregroundStyle(isOn ? Color.primary : Color.secondary)
                if added > 0 {
                    Text("+\(added)")
                        .foregroundStyle(Color.green.opacity(0.9))
                }
                if removed > 0 {
                    Text("−\(removed)")
                        .foregroundStyle(Color.red.opacity(0.85))
                }
            }
            .scaledFont(.system(size: 10, weight: .medium).monospacedDigit())
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                    .fill(isOn ? Color.accentColor.opacity(0.35) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(isOn ? "Hide Changes (\u{2325}\u{2318}C)" : "Show Changes since the Last Commit (\u{2325}\u{2318}C)")
        .accessibilityLabel("Changes")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
