import SwiftUI

// The app's Liquid Glass vocabulary. Glass itself is always the system's
// (`glassEffect`, `GlassEffectContainer`, `.buttonStyle(.glass)`,
// toolbar items, the split view's sidebar): these helpers only name the
// shapes we use so every bar looks the same. Rules:
// - Glass is chrome (bars, floating controls), never content (terminal
//   text, file contents, lists of rows).
// - Never glass on glass: a control inside a glass bar or the glass
//   sidebar is plain, with `SegmentHighlight` marking the selected one.
// - Neighbouring glass shapes share one `GlassEffectContainer`.

public extension View {
    /// A capsule of the system's regular glass: a bar of tabs, a group of
    /// controls, a floating status line. Interactive by default (it flexes
    /// and lights under the pointer, as on iOS); pass `false` for a capsule
    /// that holds no control (a toast).
    func glassCapsule(interactive: Bool = true) -> some View {
        glassEffect(.regular.interactive(interactive), in: Capsule())
    }

    /// A rounded rectangle of the system's regular glass, for floating
    /// panels that hold more than one line (toasts, HUDs).
    func glassPanel(cornerRadius: CGFloat = AppShellTokens.radiusCard) -> some View {
        glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// The selected / hovered look of one segment inside a glass bar
    /// (a tab in the dock, a session tab, a starred project). Not glass:
    /// a lifted platter (`NSColor.controlColor`) on the bar's glass, tinted
    /// and outlined in `selectedInk`: the bare platter was white on light
    /// glass and you couldn't tell which project or tab was the current one.
    func segmentHighlight(isSelected: Bool, hovering: Bool = false) -> some View {
        background {
            if isSelected {
                Capsule()
                    .fill(AppShellTokens.selectedSegment)
                    .overlay(Capsule().fill(AppShellTokens.selectedInk.opacity(0.14)))
                    .overlay(Capsule().strokeBorder(AppShellTokens.selectedInk.opacity(0.45), lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            } else {
                Capsule().fill(Color.primary.opacity(hovering ? 0.07 : 0))
            }
        }
    }
}

/// A row of glass bars and glass buttons that sit side by side: one
/// `GlassEffectContainer`, so neighbouring glass blends and morphs as one
/// material instead of each shape sampling the others.
public struct GlassBarRow<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    public init(spacing: CGFloat = 8, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        GlassEffectContainer(spacing: spacing) {
            HStack(spacing: spacing) { content() }
        }
    }
}

public extension View {
    /// Content (a file viewer, a document, a table) on a rounded sheet
    /// under the glass chrome. Not glass: an opaque content surface,
    /// clipped to the sheet's corners.
    func contentSheet(cornerRadius: CGFloat = AppShellTokens.radiusSheet) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(AppShellTokens.contentBackground, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}
