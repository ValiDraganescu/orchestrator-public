import AppKit
import SwiftUI

// Floating bars, iOS style: the app's tab dock and the Projects session tab
// bar are `safeAreaBar`s (SwiftUI's own floating bar: it insets the safe
// area and lets scroll views run under it with the scroll edge effect).
// Content that should also run under them (the terminal's sheet, the main
// lists) wraps itself in `UnderFloatingBars`, which hands back the bars'
// insets so what must stay reachable (the terminal's last lines, a list's
// last rows) is kept clear of them.

/// Lays `content` out under the floating bars on `edges` (it ignores the
/// container safe area there) and passes it the bars' insets, measured from
/// the safe area it ignores. Use the insets as padding around content that
/// can't scroll clear (a terminal) or as `contentMargins` for scroll content.
public struct UnderFloatingBars<Content: View>: View {
    let edges: Edge.Set
    @ViewBuilder let content: (EdgeInsets) -> Content
    @State private var insets = EdgeInsets()

    public init(_ edges: Edge.Set = [.top, .bottom], @ViewBuilder content: @escaping (EdgeInsets) -> Content) {
        self.edges = edges
        self.content = content
    }

    public var body: some View {
        content(applied)
            .ignoresSafeArea(.container, edges: edges)
            .background {
                // Spans the bars too, so its safe-area insets are theirs.
                Color.clear
                    .ignoresSafeArea(.container, edges: edges)
                    .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets = $0 }
            }
    }

    /// Only the edges this view runs under.
    private var applied: EdgeInsets {
        EdgeInsets(top: edges.contains(.top) ? insets.top : 0,
                   leading: 0,
                   bottom: edges.contains(.bottom) ? insets.bottom : 0,
                   trailing: 0)
    }
}

public extension View {
    /// A floating bar's capsule: the system's clear, interactive glass over
    /// a dimming veil of the window's ground, so the content passing under
    /// it shows through while labels keep at least 4.5:1 (primary text on
    /// the veil, light and dark, over any backdrop).
    func floatingBarCapsule() -> some View {
        background(Capsule().fill(AppShellTokens.floatingBarVeil))
            .glassEffect(.clear.interactive(), in: Capsule())
    }
}

public extension AppShellTokens {
    /// The dimming under clear glass on a floating bar: the window's ground
    /// at 75%. With primary text that holds 4.5:1 even over a black (light
    /// mode) or white (dark mode) backdrop.
    static let floatingBarVeil = Color(nsColor: .windowBackgroundColor).opacity(0.75)
}

public extension View {
    /// Scrolling content (a list on its sheet) that runs under the floating
    /// bars on `edges`: the bars' height comes back as scroll content
    /// margins, so the first and last rows can always scroll clear of them.
    /// Only for SwiftUI scroll views: AppKit-backed content (an editor, a
    /// table, a terminal) takes the insets as padding instead.
    func scrollsUnderFloatingBars(_ edges: Edge.Set = .bottom) -> some View {
        UnderFloatingBars(edges) { bars in
            self
                .contentMargins(.top, bars.top, for: .scrollContent)
                .contentMargins(.bottom, bars.bottom, for: .scrollContent)
        }
    }
}
