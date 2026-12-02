import SwiftUI

/// Shared visual constants for components in `OrchestratorUI` and any
/// consuming app. This is a flat namespace of `public static let`
/// values — not a theme system. Consumers may read these directly
/// (`AppShellTokens.panelBackground`) when composing their own views;
/// the indirection exists purely so that tweaking a value updates
/// every primitive in one place instead of grepping for hex literals.
///
/// Colors are semantic (they follow light / dark); glass is never a
/// token: use the system's `glassEffect` / glass button styles.
public enum AppShellTokens {
    // MARK: - Surfaces
    //
    // Semantic AppKit colors, so every surface follows the system
    // appearance (light and dark). Chrome (sidebars, toolbars, the tab
    // dock) is the system's Liquid Glass; these are the content surfaces
    // under it. Never paint a sidebar or toolbar with one of these: an
    // opaque fill there hides the glass.

    /// Info pane / card / panel background: a raised content surface.
    public static let panelBackground = Color(nsColor: .controlBackgroundColor)

    /// Primary content background (lists, tables, documents).
    public static let contentBackground = Color(nsColor: .textBackgroundColor)

    /// Sidebar background: clear, so the split view's glass sidebar
    /// shows through.
    public static let sidebarBackground = Color.clear

    /// Sticky footer / header band — a very subtle overlay on whatever
    /// surface is underneath, so the strip reads as separate without a
    /// hard divider.
    public static let dividerOverlay = Color.primary.opacity(0.04)

    /// Every popover's ground (`solidPopover`): opaque, so rows and their
    /// grey secondary text never sit over a terminal or a file tree seen
    /// through the system's glass popover.
    public static let popoverBackground = Color(nsColor: .windowBackgroundColor)

    /// Opaque fallback behind a popover-like surface that can't be glass
    /// (it sits on glass already). Floating toasts use glass instead.
    public static let toastBackground = Color(nsColor: .windowBackgroundColor)

    /// Drag-handle / grip strip background.
    public static let gripBackground = Color(nsColor: .windowBackgroundColor)

    /// The surface of a selected segment / tab on a glass bar: white in
    /// light mode, a light veil in dark (`NSColor.controlColor`).
    public static let selectedSegment = Color(nsColor: .controlColor)

    // MARK: - Radii

    public static let radiusSmall: CGFloat = 4
    public static let radiusMedium: CGFloat = 6
    public static let radiusCard: CGFloat = 12
    /// Large content sheets (the terminal, the file viewer) under glass
    /// chrome.
    public static let radiusSheet: CGFloat = 18

    // MARK: - Padding scale

    /// How far a sheet's content sits in from the sheet's edge (the
    /// terminal's text). The bars floating over a sheet use it too
    /// (`SessionTabsBar`), so "+", the tabs and the text share one left edge.
    public static let sheetContentInset: CGFloat = 16

    public static let paddingXS: CGFloat = 4
    public static let paddingS: CGFloat = 6
    public static let paddingM: CGFloat = 8
    public static let paddingL: CGFloat = 12
    public static let paddingXL: CGFloat = 16
    public static let paddingXXL: CGFloat = 24

    // MARK: - Window chrome
    //
    // In `.hiddenTitleBar` window style the AppKit traffic-lights +
    // NavigationSplitView's auto-injected sidebar toggle still occupy
    // a strip across the top of the window. The strip is ~28pt tall;
    // any column content that starts inside this region overlaps the
    // toggle visually. Reserve this height at the top of a sidebar
    // (e.g. via a `Color.clear.frame(height:)`) so the toggle has
    // somewhere to live above your own content.
    public static let titleBarInsetHeight: CGFloat = 28

    // MARK: - Strokes

    public static let cardStroke = Color.secondary.opacity(0.25)
    public static let cardStrokeWidth: CGFloat = 0.5

    // MARK: - Semantic accents

    public static let successDot: Color = .green
    /// Also used as text (proxy stopped, holds): deepened in light mode.
    public static let warningDot: Color = Color.orange.asText
    public static let dangerDot: Color = .red
    public static let mutedDot: Color = .gray
}
