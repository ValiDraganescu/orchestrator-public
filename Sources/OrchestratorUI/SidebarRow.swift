import SwiftUI

/// Leading icon for a `SidebarRow`. Pick the case that matches the
/// row's role:
/// - `.symbol(name)` — SF Symbol drawn in the row's primary tint.
/// - `.symbolTinted(name, color)` — SF Symbol with an explicit color
///   (e.g. a yellow star for Favorites).
/// - `.colorDot(color)` — small colored circle (for tag rows).
/// - `.badge(letter, color)` — letter in a colored rounded rect.
/// - `.custom(view)` — escape hatch for unusual leading visuals
///   (e.g. a sparkle-in-accent-square for system rows).
public enum SidebarRowIcon {
    case symbol(String)
    case symbolTinted(name: String, color: Color)
    case colorDot(Color)
    case badge(letter: String, color: Color)
    case custom(AnyView)
}

/// Full-width row-background progress fill for a `SidebarRow`. Drawn
/// behind the icon + label, inside the same rounded-rect shape the
/// selection highlight uses, so it reads as the row's own background
/// (the way the Team section's selected row reads as a solid blue
/// fill). `fraction` is the share of the row width painted in `tint`
/// from the **leading** edge; the remainder is a dim track.
///
/// When the row is selected the fill is suppressed — the accent
/// selection background takes the whole rect and a progress fill under
/// it would only muddy the color.
public struct SidebarRowProgressFill {
    /// Painted share of the row, `0...1`, from the leading edge.
    public let fraction: Double
    /// Color of the painted leading portion.
    public let tint: Color
    /// Color of the unpainted trailing track.
    public let track: Color

    public init(fraction: Double, tint: Color, track: Color) {
        self.fraction = min(max(fraction, 0), 1)
        self.tint = tint
        self.track = track
    }
}

/// Single configurable sidebar row. Handles selection background,
/// hover, icon, optional status dot, optional badge count, optional
/// "externally modified" indicator, optional drag-grip on hover,
/// optional trailing slot, and right-click context menu.
///
/// Hover is the **one piece of internal state** in this component —
/// it's transient visual feedback (cursor over the row) that the
/// caller never reads back. Keeping it inside avoids a binding per
/// row in every consumer. If a caller needs hover-driven behavior
/// the right move is to add an `onHoverChanged` callback, not lift
/// the state.
///
/// All other state (selection, badge counts, expanded state) is
/// caller-owned per the project's stateless-primitive convention.
public struct SidebarRow<ID: Hashable, Trailing: View, Menu: View>: View {
    let id: ID
    let isSelected: Bool
    let label: String
    let icon: SidebarRowIcon
    let statusDot: Color?
    let badge: Int?
    let progressFill: SidebarRowProgressFill?
    let externallyModified: Bool
    let dragURL: URL?
    let tint: Color?
    let onTap: () -> Void
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var contextMenu: () -> Menu

    @State private var hovered = false

    public init(
        id: ID,
        isSelected: Bool,
        label: String,
        icon: SidebarRowIcon,
        statusDot: Color? = nil,
        badge: Int? = nil,
        progressFill: SidebarRowProgressFill? = nil,
        externallyModified: Bool = false,
        dragURL: URL? = nil,
        tint: Color? = nil,
        onTap: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder contextMenu: @escaping () -> Menu
    ) {
        self.id = id
        self.isSelected = isSelected
        self.label = label
        self.icon = icon
        self.statusDot = statusDot
        self.badge = badge
        self.progressFill = progressFill
        self.externallyModified = externallyModified
        self.dragURL = dragURL
        self.tint = tint
        self.onTap = onTap
        self.trailing = trailing
        self.contextMenu = contextMenu
    }

    public var body: some View {
        Button(action: onTap) {
            HStack(spacing: AppShellTokens.paddingM) {
                if let dot = statusDot {
                    Circle().fill(dot).frame(width: 7, height: 7)
                } else {
                    iconView
                }
                Text(label)
                    .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                if externallyModified {
                    Text("M")
                        .scaledFont(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.orange.asText)
                        .frame(width: 12, height: 12)
                        .background(
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(isSelected ? Color.white.opacity(0.15) : Color.orange.opacity(0.16))
                        )
                        .help("Modified externally \u{2014} click to reload")
                }
                Spacer()
                if dragURL != nil && hovered {
                    Image(systemName: "line.3.horizontal")
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.7) : .secondary)
                        .help("Drag to a terminal to paste the path")
                }
                if let badge, badge > 0 {
                    Text("\(badge)")
                        .scaledFont(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.4)))
                        .foregroundStyle(.white)
                }
                trailing()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, AppShellTokens.paddingXS)
            .background(rowBackground)
            .padding(.horizontal, AppShellTokens.paddingS)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .contextMenu { contextMenu() }
        .draggableIf(dragURL)
    }

    /// Row background: the accent selection fill when selected,
    /// otherwise the optional progress fill, otherwise nothing. The
    /// progress fill paints a leading `tint` portion over a dim `track`,
    /// both clipped to the selection shape so it reads as the row's
    /// own background.
    @ViewBuilder
    private var rowBackground: some View {
        let shape = RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
        if isSelected {
            shape.fill(Color.accentColor)
        } else if let progressFill {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(progressFill.track)
                    Rectangle()
                        .fill(progressFill.tint)
                        .frame(width: geo.size.width * CGFloat(progressFill.fraction))
                }
            }
            .clipShape(shape)
        } else {
            shape.fill(Color.clear)
        }
    }

    @ViewBuilder
    private var iconView: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
                .scaledFont(.system(size: 11))
                .frame(width: 14)
                .foregroundStyle(isSelected ? AnyShapeStyle(Color.white) : AnyShapeStyle(Self.readable(tint) ?? AppShellTokens.secondaryInk))
        case .symbolTinted(let name, let color):
            Image(systemName: name)
                .scaledFont(.system(size: 11))
                .frame(width: 14)
                .foregroundStyle(isSelected ? Color.white : color)
        case .colorDot(let color):
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
                .frame(width: 14)
        case .badge(let letter, let color):
            Text(letter)
                .scaledFont(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 14, height: 14)
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall - 1, style: .continuous)
                        .fill(color)
                )
        case .custom(let view):
            view
        }
    }

    private var textColor: Color {
        if isSelected { return .white }
        return Self.readable(tint) ?? .primary
    }

    /// A row tinted `Color.secondary` takes the readable secondary ink
    /// (the system grey washes out on the glass sidebar).
    static func readable(_ tint: Color?) -> Color? {
        tint == .secondary ? AppShellTokens.secondaryInk : tint
    }
}

public extension SidebarRow where Trailing == EmptyView, Menu == EmptyView {
    init(
        id: ID,
        isSelected: Bool,
        label: String,
        icon: SidebarRowIcon,
        statusDot: Color? = nil,
        badge: Int? = nil,
        progressFill: SidebarRowProgressFill? = nil,
        externallyModified: Bool = false,
        dragURL: URL? = nil,
        tint: Color? = nil,
        onTap: @escaping () -> Void
    ) {
        self.init(
            id: id,
            isSelected: isSelected,
            label: label,
            icon: icon,
            statusDot: statusDot,
            badge: badge,
            progressFill: progressFill,
            externallyModified: externallyModified,
            dragURL: dragURL,
            tint: tint,
            onTap: onTap,
            trailing: { EmptyView() },
            contextMenu: { EmptyView() }
        )
    }
}

public extension SidebarRow where Trailing == EmptyView {
    init(
        id: ID,
        isSelected: Bool,
        label: String,
        icon: SidebarRowIcon,
        statusDot: Color? = nil,
        badge: Int? = nil,
        progressFill: SidebarRowProgressFill? = nil,
        externallyModified: Bool = false,
        dragURL: URL? = nil,
        tint: Color? = nil,
        onTap: @escaping () -> Void,
        @ViewBuilder contextMenu: @escaping () -> Menu
    ) {
        self.init(
            id: id,
            isSelected: isSelected,
            label: label,
            icon: icon,
            statusDot: statusDot,
            badge: badge,
            progressFill: progressFill,
            externallyModified: externallyModified,
            dragURL: dragURL,
            tint: tint,
            onTap: onTap,
            trailing: { EmptyView() },
            contextMenu: contextMenu
        )
    }
}

public extension SidebarRow where Menu == EmptyView {
    init(
        id: ID,
        isSelected: Bool,
        label: String,
        icon: SidebarRowIcon,
        statusDot: Color? = nil,
        badge: Int? = nil,
        progressFill: SidebarRowProgressFill? = nil,
        externallyModified: Bool = false,
        dragURL: URL? = nil,
        tint: Color? = nil,
        onTap: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.init(
            id: id,
            isSelected: isSelected,
            label: label,
            icon: icon,
            statusDot: statusDot,
            badge: badge,
            progressFill: progressFill,
            externallyModified: externallyModified,
            dragURL: dragURL,
            tint: tint,
            onTap: onTap,
            trailing: trailing,
            contextMenu: { EmptyView() }
        )
    }
}

private extension View {
    /// Attach `.draggable(url)` only when `url != nil`. SwiftUI's
    /// `.draggable` requires a non-optional Transferable; this wrapper
    /// avoids a Group/AnyView branch in the row body.
    @ViewBuilder
    func draggableIf(_ url: URL?) -> some View {
        if let url {
            self.draggable(url)
        } else {
            self
        }
    }
}

/// Trailing count text for a `SidebarRow`. The selected color is
/// dimmed white so it stays legible on the accent fill; the
/// unselected color is `.secondary`.
///
/// Pass directly into a `SidebarRow`'s `trailing` slot when the
/// row's trailing visual is just a count (the most common case for
/// sidebar lists with item counters):
///
/// ```
/// SidebarRow(
///     id: item, isSelected: selected, label: "Favorites",
///     icon: .symbol("star.fill"),
///     onTap: { ... },
///     trailing: { SidebarRowCount(count: 4, isSelected: selected) }
/// )
/// ```
public struct SidebarRowCount: View {
    let count: Int
    let isSelected: Bool

    public init(count: Int, isSelected: Bool) {
        self.count = count
        self.isSelected = isSelected
    }

    public var body: some View {
        Text("\(count)")
            .scaledFont(.system(size: 11))
            .foregroundStyle(isSelected ? Color.white.opacity(0.75) : .secondary)
    }
}
