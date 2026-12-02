import SwiftUI

/// Description of one tab rendered by `AppShellTabsBar`. Caller-defined
/// so the bar stays agnostic to whichever enum (or struct) backs the
/// tab set in the consuming app.
public struct AppShellTabItem<Tab: Hashable>: Identifiable {
    public let tab: Tab
    public let label: String
    public let icon: String
    /// Short text after the label ("5"): a count the tab wants seen from
    /// anywhere. nil = none.
    public let badge: String?

    public var id: Tab { tab }

    public init(tab: Tab, label: String, icon: String, badge: String? = nil) {
        self.tab = tab
        self.label = label
        self.icon = icon
        self.badge = badge
    }
}

/// Visual placement for `AppShellTabsBar`. The bar reuses the same
/// buttons in both spots but tweaks chrome (divider, spacing, fill).
public enum AppShellTabsBarStyle: Sendable {
    /// Hosted in `AppShellLayout`'s top bar (replaces the title text).
    /// Compact, left-aligned, no divider — the parent draws one.
    case topBar
    /// Hosted as a `safeAreaBar(edge: .bottom)`: a Liquid Glass dock that
    /// floats over the page, centred.
    case bottomBar
}

/// Horizontal tab strip. Selection is owned by the caller via a
/// `Binding`. Drop into `AppShellLayout`'s `topLeading` slot
/// (`style: .topBar`) or `bottomBar` slot (`style: .bottomBar`).
///
/// Reordering is opt-in: pass `onMove` and the tabs can be dragged
/// (the tab lifts and follows the pointer, neighbours slide out of the
/// way, the caller persists the order) and get a context menu with
/// Move Left / Move Right (+ Reset Tab Order when `onResetOrder` is set).
/// The order itself stays the caller's — `items` is rendered as given.
public struct AppShellTabsBar<Tab: Hashable>: View {
    let items: [AppShellTabItem<Tab>]
    let style: AppShellTabsBarStyle
    @Binding var selection: Tab
    /// Move `tab` so it ends up at index `to`. Nil = fixed order.
    let onMove: ((Tab, Int) -> Void)?
    /// Restore the default order; nil hides the menu item.
    let onResetOrder: (() -> Void)?

    /// The dock's height (the capsule plus its margin above).
    public static var height: CGFloat { 46 }

    public init(
        items: [AppShellTabItem<Tab>],
        selection: Binding<Tab>,
        style: AppShellTabsBarStyle = .bottomBar,
        onMove: ((Tab, Int) -> Void)? = nil,
        onResetOrder: (() -> Void)? = nil
    ) {
        self.items = items
        self.style = style
        self._selection = selection
        self.onMove = onMove
        self.onResetOrder = onResetOrder
    }

    /// The tab being dragged: where it was grabbed and how far it moved,
    /// in the strip's coordinate space.
    private struct Drag {
        let tab: Tab
        let startMidX: CGFloat
        let size: CGSize
        var translation: CGFloat
    }

    @State private var drag: Drag?
    @State private var frames: [AnyHashable: CGRect] = [:]
    private let space = "AppShellTabsBar"

    public var body: some View {
        switch style {
        case .topBar:
            row(spacing: 4)
        case .bottomBar:
            // A floating Liquid Glass dock, centred under the page: one
            // capsule of system glass holding the tabs, the selected one
            // on a lifted platter. Never wider than the window: the dock
            // shares a column with the page above, so one that didn't fit
            // widened the whole tab past the window's edge. Labels with
            // room, then tighter, then icons only (the label stays the
            // tooltip).
            ViewThatFits(in: .horizontal) {
                dock(spacing: 2, labels: true)
                dock(spacing: 0, labels: true, compact: true)
                dock(spacing: 0, labels: false, compact: true)
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .padding(.bottom, 8)
        }
    }

    private func dock(spacing: CGFloat, labels: Bool, compact: Bool = false) -> some View {
        GlassEffectContainer {
            row(spacing: spacing, labels: labels, compact: compact)
                .padding(4)
                // Floats over the page (a `safeAreaBar`): clear,
                // interactive glass over a dimming veil.
                .floatingBarCapsule()
        }
        .padding(.horizontal, 16)
        .fixedSize()
    }

    private func row(spacing: CGFloat, labels: Bool = true, compact: Bool = false) -> some View {
        HStack(spacing: spacing) {
            ForEach(items) { item in
                tabButton(item, labels: labels, compact: compact)
                    // The dragged tab's slot stays as a gap; the floating
                    // copy in the overlay is what follows the pointer.
                    .opacity(drag?.tab == item.tab ? 0 : 1)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: TabFramesKey.self,
                                value: [AnyHashable(item.tab): geo.frame(in: .named(space))]
                            )
                        }
                    )
                    .contextMenu { if onMove != nil { reorderMenu(for: item) } }
            }
        }
        .coordinateSpace(name: space)
        .onPreferenceChange(TabFramesKey.self) { frames = $0 }
        // ONE gesture on the strip, not one per tab: a per-tab gesture got
        // handed to whichever tab slid into the dragged tab's slot after a
        // move, so every reorder restarted the drag on a neighbour.
        .highPriorityGesture(reorderGesture, including: onMove == nil ? .subviews : .all)
        .overlay(alignment: .topLeading) {
            if let drag, let item = items.first(where: { $0.tab == drag.tab }) {
                tabButton(item, labels: labels, compact: compact)
                    .frame(width: drag.size.width, height: drag.size.height)
                    .background(
                        Capsule()
                            .fill(AppShellTokens.selectedSegment)
                            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    )
                    .scaleEffect(1.06)
                    .position(x: drag.startMidX + drag.translation, y: frames[AnyHashable(drag.tab)]?.midY ?? drag.size.height / 2)
                    .allowsHitTesting(false)
            }
        }
    }

    private func tabButton(_ item: AppShellTabItem<Tab>, labels: Bool, compact: Bool = false) -> some View {
        AppShellTabButton(
            label: item.label,
            icon: item.icon,
            badge: item.badge,
            showsLabel: labels,
            compact: compact,
            isSelected: selection == item.tab,
            help: onMove == nil ? item.label : "\(item.label) — drag to reorder",
            action: { selection = item.tab }
        )
    }

    /// Past 6pt of movement the press is a drag, not a click (a click
    /// still reaches the tab's button). The grabbed tab is the one under
    /// the press; while it moves, its new index is how many OTHER tabs
    /// have their centre left of the pointer — measured on the live
    /// layout, so a neighbour that just slid aside can't bounce it back.
    private var reorderGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(space))
            .onChanged { value in
                guard let onMove else { return }
                if drag == nil {
                    guard let grabbed = items.first(where: { frames[AnyHashable($0.tab)]?.contains(value.startLocation) == true }),
                          let frame = frames[AnyHashable(grabbed.tab)] else { return }
                    drag = Drag(tab: grabbed.tab, startMidX: frame.midX, size: frame.size, translation: 0)
                }
                guard var current = drag else { return }
                current.translation = value.translation.width
                drag = current
                let x = current.startMidX + current.translation
                let target = items.filter { other in
                    other.tab != current.tab && (frames[AnyHashable(other.tab)]?.midX ?? .infinity) < x
                }.count
                if items.firstIndex(where: { $0.tab == current.tab }) != target {
                    withAnimation(.easeOut(duration: 0.16)) { onMove(current.tab, target) }
                }
            }
            .onEnded { _ in
                withAnimation(.easeOut(duration: 0.12)) { drag = nil }
            }
    }

    @ViewBuilder
    private func reorderMenu(for item: AppShellTabItem<Tab>) -> some View {
        let index = items.firstIndex(where: { $0.tab == item.tab }) ?? 0
        Button("Move Left") { withAnimation { onMove?(item.tab, index - 1) } }
            .disabled(index == 0)
        Button("Move Right") { withAnimation { onMove?(item.tab, index + 1) } }
            .disabled(index == items.count - 1)
        if let onResetOrder {
            Divider()
            Button("Reset Tab Order") { withAnimation { onResetOrder() } }
        }
    }
}

/// Each tab's frame in the strip's coordinate space, keyed by tab.
private struct TabFramesKey: PreferenceKey {
    static var defaultValue: [AnyHashable: CGRect] { [:] }
    static func reduce(value: inout [AnyHashable: CGRect], nextValue: () -> [AnyHashable: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct AppShellTabButton: View {
    let label: String
    let icon: String
    let badge: String?
    let showsLabel: Bool
    var compact: Bool = false
    let isSelected: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .scaledFont(.system(size: 13, weight: isSelected ? .semibold : .regular))
                if showsLabel {
                    Text(label)
                        .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
                if let badge {
                    Text(badge)
                        .scaledFont(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.10)))
                }
            }
            .foregroundStyle(isSelected ? AppShellTokens.selectedInk : Color.primary)
            .padding(.horizontal, compact ? 9 : 13)
            .frame(height: 32)
            .segmentHighlight(isSelected: isSelected, hovering: hovering)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(badge.map { "\(label), \($0)" } ?? label)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
