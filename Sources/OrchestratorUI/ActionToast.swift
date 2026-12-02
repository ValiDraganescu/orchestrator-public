import SwiftUI

/// Lower-corner ephemeral toast acknowledging a one-shot action
/// (button click, copy, spawn, dismiss). The caller owns visibility
/// — typically as a `String?` state that gets set on the action and
/// cleared by `scheduleDismiss` after a delay.
public struct ActionToast: View {
    let text: String
    let icon: String
    let iconColor: Color

    public init(
        text: String,
        icon: String = "checkmark.circle.fill",
        iconColor: Color = .green
    ) {
        self.text = text
        self.icon = icon
        self.iconColor = iconColor
    }

    public var body: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .scaledFont(.system(size: 12))
            Text(text).scaledFont(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        // Floats over content: the system's glass.
        .glassCapsule(interactive: false)
    }

    /// Schedule auto-dismiss: after `seconds`, if the bound value is
    /// still equal to whatever it was when the timer was scheduled
    /// (i.e. no newer toast superseded this one), clear it to nil.
    ///
    /// Typical usage from the caller:
    /// ```
    /// .onChange(of: lastAction) { _, value in
    ///     guard value != nil else { return }
    ///     ActionToast.scheduleDismiss(current: $lastAction)
    /// }
    /// ```
    public static func scheduleDismiss(
        after seconds: Double = 2.5,
        current: Binding<String?>
    ) {
        let captured = current.wrappedValue
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            if current.wrappedValue == captured {
                current.wrappedValue = nil
            }
        }
    }
}
