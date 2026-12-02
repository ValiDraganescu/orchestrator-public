import SwiftUI
import AppKit

/// One run configuration, as seen by `RunConfigToolbar`. Caller-defined
/// so the component stays agnostic of any app-specific config model.
public struct RunConfigToolbarItem<ID: Hashable>: Identifiable {
    public let id: ID
    public let name: String
    public let icon: RunConfigIcon
    /// True when the underlying `.orchestrator/runs/<name>.json` has
    /// uncommitted edits versus the working tree. Surfaces as a small
    /// "•" indicator on the dropdown row.
    public let dirty: Bool

    public init(id: ID, name: String, icon: RunConfigIcon, dirty: Bool = false) {
        self.id = id
        self.name = name
        self.icon = icon
        self.dirty = dirty
    }
}

/// Visual leading icon for a run configuration row. Kept narrow on
/// purpose — IntelliJ uses a small badge, so we mirror that.
public enum RunConfigIcon: Sendable {
    /// SF Symbol name.
    case symbol(String)
    /// Single-glyph badge (e.g. "n" in a colored square, matching the
    /// red "n" in the IntelliJ screenshot).
    case badge(letter: String, color: Color)
}

/// Static menu entries that appear below the configurations list.
public struct RunConfigStaticEntry: Identifiable {
    public let id = UUID()
    public let label: String
    public let action: () -> Void

    public init(label: String, action: @escaping () -> Void) {
        self.label = label
        self.action = action
    }
}

/// IntelliJ-style run-configuration toolbar component. Lives inside a
/// `ToolbarItem` (typically `.primaryAction`) on the macOS title bar.
///
/// Layout: `[ icon  name  ▾ ]  [▶]  [🐞]  [⋯]`
///   • Tapping the selector pill opens an `NSPopover` with rich rows
///     (icon + name + inline run/debug/overflow). SwiftUI `Menu`
///     can't host interactive sub-controls inside items, hence the
///     `NSPopover` backing.
///   • Run, Debug, and overflow buttons sit alongside as siblings.
///
/// Stateless — selection and the action callbacks are owned by the
/// caller. Generic over the config ID so callers can plug in their own
/// model.
public struct RunConfigToolbar<ID: Hashable>: View {
    let items: [RunConfigToolbarItem<ID>]
    @Binding var selection: ID?
    let staticEntries: [RunConfigStaticEntry]
    let onRun: (ID) -> Void
    let onDebug: (ID) -> Void
    let onOverflow: (ID) -> Void

    @State private var popoverShown = false

    public init(
        items: [RunConfigToolbarItem<ID>],
        selection: Binding<ID?>,
        staticEntries: [RunConfigStaticEntry] = [],
        onRun: @escaping (ID) -> Void,
        onDebug: @escaping (ID) -> Void,
        onOverflow: @escaping (ID) -> Void = { _ in }
    ) {
        self.items = items
        self._selection = selection
        self.staticEntries = staticEntries
        self.onRun = onRun
        self.onDebug = onDebug
        self.onOverflow = onOverflow
    }

    public var body: some View {
        HStack(spacing: 12) {
            selectorPill
            runButton
            debugButton
        }
        .padding(.horizontal, 12)
    }

    private var selectorPill: some View {
        Button {
            popoverShown.toggle()
        } label: {
            HStack(spacing: 8) {
                if let current = currentItem {
                    RunConfigIconView(icon: current.icon, size: 14)
                    Text(current.name)
                        .scaledFont(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                } else {
                    Text("No configuration")
                        .scaledFont(.system(size: 12, weight: .medium))
                        .foregroundStyle(AppShellTokens.secondaryInk)
                }
                Image(systemName: "chevron.down")
                    .scaledFont(.system(size: 9, weight: .semibold))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(currentItem?.name ?? "Run configurations")
        .solidPopover(isPresented: $popoverShown, arrowEdge: .bottom) {
            RunConfigPopover(
                items: items,
                selection: $selection,
                staticEntries: staticEntries,
                onRun: { id in popoverShown = false; onRun(id) },
                onDebug: { id in popoverShown = false; onDebug(id) },
                onOverflow: { id in popoverShown = false; onOverflow(id) },
                onSelect: { id in selection = id; popoverShown = false }
            )
        }
    }

    private var runButton: some View {
        Button {
            if let id = selection { onRun(id) }
        } label: {
            Image(systemName: "play.fill")
                .scaledFont(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.green.opacity(selection == nil ? 0.4 : 0.9))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selection == nil)
        .help("Run")
    }

    private var debugButton: some View {
        Button {
            if let id = selection { onDebug(id) }
        } label: {
            Image(systemName: "ant.fill")
                .scaledFont(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.green.opacity(selection == nil ? 0.4 : 0.9))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selection == nil)
        .help("Debug")
    }

    private var currentItem: RunConfigToolbarItem<ID>? {
        guard let selection else { return nil }
        return items.first(where: { $0.id == selection })
    }
}

// MARK: - Popover

/// The rich-row dropdown anchored to the selector pill. Each row hosts
/// inline run/debug/overflow buttons — SwiftUI `Menu` can't, hence the
/// `NSPopover`-backed implementation.
private struct RunConfigPopover<ID: Hashable>: View {
    let items: [RunConfigToolbarItem<ID>]
    @Binding var selection: ID?
    let staticEntries: [RunConfigStaticEntry]
    let onRun: (ID) -> Void
    let onDebug: (ID) -> Void
    let onOverflow: (ID) -> Void
    let onSelect: (ID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                RunConfigPopoverRow(
                    item: item,
                    isSelected: item.id == selection,
                    onSelect: { onSelect(item.id) },
                    onRun: { onRun(item.id) },
                    onDebug: { onDebug(item.id) },
                    onOverflow: { onOverflow(item.id) }
                )
            }
            if !staticEntries.isEmpty {
                Divider().padding(.vertical, 4)
                ForEach(staticEntries) { entry in
                    Button(action: entry.action) {
                        Text(entry.label)
                            .scaledFont(.system(size: 12))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(minWidth: 260)
    }
}

private struct RunConfigPopoverRow<ID: Hashable>: View {
    let item: RunConfigToolbarItem<ID>
    let isSelected: Bool
    let onSelect: () -> Void
    let onRun: () -> Void
    let onDebug: () -> Void
    let onOverflow: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    RunConfigIconView(icon: item.icon, size: 14)
                    Text(item.name)
                        .scaledFont(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                    if item.dirty {
                        // "•" indicator: uncommitted edits to this
                        // config's JSON. Matches the convention macOS
                        // apps use to mark unsaved files.
                        Text("\u{2022}")
                            .scaledFont(.system(size: 11, weight: .bold))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.orange)
                            .help("Uncommitted changes to this configuration")
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            inlineButton(icon: "play.fill", help: "Run", action: onRun)
            inlineButton(icon: "ant.fill", help: "Debug", action: onDebug)
            inlineButton(icon: "ellipsis", help: "More", action: onOverflow)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(rowBackground)
        .onHover { hovered = $0 }
    }

    private func inlineButton(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .scaledFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isSelected {
            Color.accentColor
        } else if hovered {
            Color.primary.opacity(0.06)
        } else {
            Color.clear
        }
    }
}

// MARK: - Icon view

private struct RunConfigIconView: View {
    let icon: RunConfigIcon
    let size: CGFloat

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
                .scaledFont(.system(size: size, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: size + 2, height: size + 2)
        case .badge(let letter, let color):
            Text(letter)
                .scaledFont(.system(size: size - 2, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white)
                .frame(width: size + 4, height: size + 4)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(color)
                )
        }
    }
}
