import SwiftUI

extension EnvironmentValues {
    /// False on a screen the window keeps mounted but hidden (the tabs in
    /// `ContentView`'s ZStack, gated by opacity): a window-wide key handler
    /// inside it (the find keys, `FindKeyCatcher`) stays out of the way.
    @Entry public var screenIsShown: Bool = true
}

/// A hidden tab's content, mounted only while its screen shows
/// (`screenIsShown`). The screen's root stays mounted, so its
/// `@StateObject`s, `@State`, hotkeys and `onChange(of: currentTab)`
/// handlers survive; only the subtree below goes, so a hidden tab costs no
/// layout, no measuring and no body updates. Use it only around views whose
/// state lives above it (or in a model / storage): a `@State` inside is
/// reset each time the tab comes back.
public struct WhileShown<Content: View>: View {
    @Environment(\.screenIsShown) private var shown
    private let content: () -> Content

    public init(@ViewBuilder _ content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        if shown {
            content()
        } else {
            Color.clear
        }
    }
}

/// A layout boundary that reports `minWidth` × `minHeight` as its minimum
/// without asking the content, and gives the content whatever it's offered.
///
/// AppKit asks an `NSHostingView` for its minimum size (`minSize()`, from
/// `_willUpdateConstraintsForSubtree` and from `layout()`) on every
/// constraints pass whose content changed, and SwiftUI answers by measuring
/// the content under a zero proposal: every mounted tab, every stack, the
/// full contents of every non-lazy scroll view. Two hosting views do this
/// in this window:
/// - the window's root, because of `.windowResizability(.contentMinSize)`
///   (Oct 2026: 19–74% of main while agents worked);
/// - each `NavigationSplitView` column (the column is its own hosting view
///   inside an `NSSplitViewItem`; the split view needs its minimum
///   thickness). Its content is a ZStack of every sidebar tab's layer, so
///   each keystroke's update re-measured Projects, Notes, Passwords and
///   Security (Nov 11 2026: ~54% of main, keystrokes queued 100–280ms).
///
/// Put it at the root of such a hosting view's content: the minimum comes
/// from its own numbers, and `sizeThatFits` never measures a child, so the
/// content is only laid out once, at the size it's placed in.
public struct MinimumSizeBoundary: Layout {
    public let minWidth: CGFloat
    public let minHeight: CGFloat

    public init(minWidth: CGFloat, minHeight: CGFloat) {
        self.minWidth = minWidth
        self.minHeight = minHeight
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: max(minWidth, proposal.width ?? minWidth), height: max(minHeight, proposal.height ?? minHeight))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }

    // No alignment guides of our own. `Layout`'s default merges the
    // children's guides, and to read them it lays the children out at the
    // asked-for size: a parent placing us (a frame, a ZStack, the split
    // view's column) would measure the whole content again, at the minimum.
    public func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }

    public func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }
}
