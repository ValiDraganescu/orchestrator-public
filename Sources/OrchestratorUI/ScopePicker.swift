import SwiftUI

// Building blocks of the sidebar's scope pickers (project, worktree): a
// row that opens a popover, the popover's rows and headers, and the
// attention pills they share.


/// One row of the scope card at the top of the sidebar: leading icon,
/// title over subtitle, trailing badges, up/down chevron. Clicking it
/// opens `popover`, which gets a `close` callback.
public struct PickerBarRow<Leading: View, Trailing: View, Popover: View>: View {
    let title: String
    let subtitle: String
    let help: String
    let leading: () -> Leading
    let trailing: () -> Trailing
    let popover: (_ close: @escaping () -> Void) -> Popover

    @State private var open = false
    @State private var hovering = false

    public init(
        title: String,
        subtitle: String,
        help: String = "",
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder popover: @escaping (_ close: @escaping () -> Void) -> Popover
    ) {
        self.title = title
        self.subtitle = subtitle
        self.help = help
        self.leading = leading
        self.trailing = trailing
        self.popover = popover
    }

    public var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: AppShellTokens.paddingM) {
                leading()
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .scaledFont(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .scaledFont(.system(size: 10))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                trailing()
                Image(systemName: "chevron.up.chevron.down")
                    .scaledFont(.system(size: 9, weight: .semibold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            // A platter inside the glass sidebar (not glass: no glass on
            // glass).
            .background(
                RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                    .fill(Color.primary.opacity(hovering || open ? 0.10 : 0.06))
            )
            .contentShape(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        // Anchored at the chevron: a popover centers on its anchor, and
        // centered on a sidebar-wide row it would hang off the window's
        // leading edge.
        .solidPopover(isPresented: $open, attachmentAnchor: .point(UnitPoint(x: 0.92, y: 1)), arrowEdge: .bottom) {
            popover { open = false }
        }
    }
}

/// Rounded square with a white glyph — the worktree picker's swatch.
/// `color` nil renders the neutral fill used for "main" / "all". `image`
/// (a worktree's generated icon) replaces the SF Symbol, tinted white.
public struct ScopeSwatch: View {
    let color: Color?
    let symbol: String
    let image: Image?
    let size: CGFloat

    public init(color: Color?, symbol: String, image: Image? = nil, size: CGFloat = 18) {
        self.color = color
        self.symbol = symbol
        self.image = image
        self.size = size
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(color ?? Color.secondary.opacity(0.35))
            .frame(width: size, height: size)
            .overlay {
                if let image {
                    image
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .foregroundStyle(.white)
                        .frame(width: size * 0.7, height: size * 0.7)
                } else {
                    Image(systemName: symbol)
                        .scaledFont(.system(size: size * 0.5, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
    }
}

/// Orange waiting-for-you count; renders nothing at zero.
public struct WaitingPill: View {
    let count: Int

    public init(count: Int) { self.count = count }

    public var body: some View {
        if count > 0 {
            HStack(spacing: 3) {
                Image(systemName: "exclamationmark.bubble.fill")
                    .scaledFont(.system(size: 9))
                Text("\(count)")
                    .scaledFont(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            // White on a deepened orange: on plain system orange it read
            // at about 2:1.
            .background(Capsule().fill(Color.orange.asText))
        }
    }
}

/// Uppercase group label inside a picker popover.
public struct PickerSectionHeader: View {
    let text: String

    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text.uppercased())
            .scaledFont(.system(size: 9, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(AppShellTokens.tertiaryInk)
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }
}

/// Hover / press highlight for popover rows (plain buttons have none).
public struct PickerRowStyle: ButtonStyle {
    let highlighted: Bool

    public init(highlighted: Bool = false) { self.highlighted = highlighted }

    public func makeBody(configuration: Configuration) -> some View {
        HoverRow(pressed: configuration.isPressed, highlighted: highlighted) { configuration.label }
    }

    private struct HoverRow<Label: View>: View {
        let pressed: Bool
        let highlighted: Bool
        @ViewBuilder let label: () -> Label
        @State private var hovering = false

        var body: some View {
            label()
                .background(
                    RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium, style: .continuous)
                        .fill(Color.primary.opacity(pressed ? 0.14 : (hovering || highlighted ? 0.08 : 0)))
                )
                .onHover { hovering = $0 }
        }
    }
}

/// "+ Label" action row at the bottom of a picker popover.
public struct PickerActionRow: View {
    let label: String
    let icon: String
    let action: () -> Void

    public init(_ label: String, icon: String = "plus", action: @escaping () -> Void) {
        self.label = label
        self.icon = icon
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: AppShellTokens.paddingM) {
                Image(systemName: icon)
                    .scaledFont(.system(size: 11, weight: .semibold))
                    .frame(width: 22)
                Text(label).scaledFont(.system(size: 12))
                Spacer()
            }
            .padding(.horizontal, AppShellTokens.paddingM)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(PickerRowStyle())
    }
}
