import SwiftUI

/// Reusable window-shell skeleton shared across Orchestrator apps.
///
/// Layout (top to bottom):
///   • macOS window title bar — caller-provided `windowToolbar`
///     (`ToolbarContent`) slot injects buttons/menus into the AppKit
///     toolbar (next to the sidebar toggle).
///   • In-app top bar (leading slot — title by default, or caller view
///     such as a tabs strip — plus an optional trailing slot)
///   • NavigationSplitView (Sidebar | Detail)
///       — Detail is a `VSplitView` so callers can stack a primary content
///         pane over an "info" pane (channel log, run output, gallery
///         metadata, ...). The info pane is optional.
///   • `bottomBar` slot (caller-provided — e.g. an app-tabs strip)
///
/// Generic over the pluggable slots so each consumer can supply its own
/// content while still getting identical chrome. Each slot has an
/// `EmptyView` / empty-toolbar overload so callers omit the ones they
/// don't need.
public struct AppShellLayout<Sidebar: View, Content: View, Info: View, TopLeading: View, TopTrailing: View, BottomBar: View, WindowToolbar: ToolbarContent>: View {
    let sidebarWidth: AppShellSidebarWidth
    let infoMinHeight: CGFloat
    let infoIdealHeight: CGFloat
    let showsInfo: Bool

    @ViewBuilder var topLeading: () -> TopLeading
    @ViewBuilder var sidebar: () -> Sidebar
    @ViewBuilder var content: () -> Content
    @ViewBuilder var info: () -> Info
    @ViewBuilder var topTrailing: () -> TopTrailing
    @ViewBuilder var bottomBar: () -> BottomBar
    var windowToolbar: () -> WindowToolbar

    public init(
        sidebarWidth: AppShellSidebarWidth = .default,
        infoMinHeight: CGFloat = 80,
        infoIdealHeight: CGFloat = 140,
        showsInfo: Bool = true,
        @ViewBuilder topLeading: @escaping () -> TopLeading,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder info: @escaping () -> Info,
        @ViewBuilder topTrailing: @escaping () -> TopTrailing,
        @ViewBuilder bottomBar: @escaping () -> BottomBar,
        windowToolbar: @escaping () -> WindowToolbar
    ) {
        self.sidebarWidth = sidebarWidth
        self.infoMinHeight = infoMinHeight
        self.infoIdealHeight = infoIdealHeight
        self.showsInfo = showsInfo
        self.topLeading = topLeading
        self.sidebar = sidebar
        self.content = content
        self.info = info
        self.topTrailing = topTrailing
        self.bottomBar = bottomBar
        self.windowToolbar = windowToolbar
    }

    public var body: some View {
        VStack(spacing: 0) {
            AppShellTopBar(leading: topLeading, trailing: topTrailing)
            NavigationSplitView {
                sidebar()
                    .navigationSplitViewColumnWidth(
                        min: sidebarWidth.min,
                        ideal: sidebarWidth.ideal,
                        max: sidebarWidth.max
                    )
            } detail: {
                detailSplit
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Suppress the auto-injected sidebar-toggle button so the
            // top bar stays clean.
            .toolbar(removing: .sidebarToggle)
            .toolbar { windowToolbar() }
            bottomBar()
        }
    }

    @ViewBuilder
    private var detailSplit: some View {
        if showsInfo {
            VSplitView {
                content()
                    .frame(minHeight: 200)
                info()
                    .frame(minHeight: infoMinHeight, idealHeight: infoIdealHeight)
            }
        } else {
            content()
        }
    }
}

public struct AppShellSidebarWidth: Sendable {
    public let min: CGFloat
    public let ideal: CGFloat
    public let max: CGFloat

    public init(min: CGFloat, ideal: CGFloat, max: CGFloat) {
        self.min = min
        self.ideal = ideal
        self.max = max
    }

    public static let `default` = AppShellSidebarWidth(min: 200, ideal: 240, max: 420)
}

// MARK: - Convenience inits

public extension AppShellLayout where TopLeading == AppShellTitle, WindowToolbar == AppShellEmptyToolbar {
    init(
        title: String,
        sidebarWidth: AppShellSidebarWidth = .default,
        infoMinHeight: CGFloat = 80,
        infoIdealHeight: CGFloat = 140,
        showsInfo: Bool = true,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder info: @escaping () -> Info,
        @ViewBuilder topTrailing: @escaping () -> TopTrailing,
        @ViewBuilder bottomBar: @escaping () -> BottomBar
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: infoMinHeight,
            infoIdealHeight: infoIdealHeight,
            showsInfo: showsInfo,
            topLeading: { AppShellTitle(title) },
            sidebar: sidebar,
            content: content,
            info: info,
            topTrailing: topTrailing,
            bottomBar: bottomBar,
            windowToolbar: { AppShellEmptyToolbar() }
        )
    }
}

public extension AppShellLayout where TopLeading == AppShellTitle, Info == EmptyView, WindowToolbar == AppShellEmptyToolbar {
    init(
        title: String,
        sidebarWidth: AppShellSidebarWidth = .default,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder topTrailing: @escaping () -> TopTrailing,
        @ViewBuilder bottomBar: @escaping () -> BottomBar
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: 0,
            infoIdealHeight: 0,
            showsInfo: false,
            topLeading: { AppShellTitle(title) },
            sidebar: sidebar,
            content: content,
            info: { EmptyView() },
            topTrailing: topTrailing,
            bottomBar: bottomBar,
            windowToolbar: { AppShellEmptyToolbar() }
        )
    }
}

public extension AppShellLayout where TopLeading == AppShellTitle, TopTrailing == EmptyView, WindowToolbar == AppShellEmptyToolbar {
    init(
        title: String,
        sidebarWidth: AppShellSidebarWidth = .default,
        infoMinHeight: CGFloat = 80,
        infoIdealHeight: CGFloat = 140,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder info: @escaping () -> Info,
        @ViewBuilder bottomBar: @escaping () -> BottomBar
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: infoMinHeight,
            infoIdealHeight: infoIdealHeight,
            showsInfo: true,
            topLeading: { AppShellTitle(title) },
            sidebar: sidebar,
            content: content,
            info: info,
            topTrailing: { EmptyView() },
            bottomBar: bottomBar,
            windowToolbar: { AppShellEmptyToolbar() }
        )
    }
}

public extension AppShellLayout where TopLeading == AppShellTitle, Info == EmptyView, TopTrailing == EmptyView, WindowToolbar == AppShellEmptyToolbar {
    init(
        title: String,
        sidebarWidth: AppShellSidebarWidth = .default,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder bottomBar: @escaping () -> BottomBar
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: 0,
            infoIdealHeight: 0,
            showsInfo: false,
            topLeading: { AppShellTitle(title) },
            sidebar: sidebar,
            content: content,
            info: { EmptyView() },
            topTrailing: { EmptyView() },
            bottomBar: bottomBar,
            windowToolbar: { AppShellEmptyToolbar() }
        )
    }
}

public extension AppShellLayout where TopLeading == AppShellTitle, Info == EmptyView, TopTrailing == EmptyView, BottomBar == EmptyView, WindowToolbar == AppShellEmptyToolbar {
    init(
        title: String,
        sidebarWidth: AppShellSidebarWidth = .default,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: 0,
            infoIdealHeight: 0,
            showsInfo: false,
            topLeading: { AppShellTitle(title) },
            sidebar: sidebar,
            content: content,
            info: { EmptyView() },
            topTrailing: { EmptyView() },
            bottomBar: { EmptyView() },
            windowToolbar: { AppShellEmptyToolbar() }
        )
    }
}

public extension AppShellLayout where TopLeading == AppShellTitle, TopTrailing == EmptyView, BottomBar == EmptyView, WindowToolbar == AppShellEmptyToolbar {
    init(
        title: String,
        sidebarWidth: AppShellSidebarWidth = .default,
        infoMinHeight: CGFloat = 80,
        infoIdealHeight: CGFloat = 140,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder info: @escaping () -> Info
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: infoMinHeight,
            infoIdealHeight: infoIdealHeight,
            showsInfo: true,
            topLeading: { AppShellTitle(title) },
            sidebar: sidebar,
            content: content,
            info: info,
            topTrailing: { EmptyView() },
            bottomBar: { EmptyView() },
            windowToolbar: { AppShellEmptyToolbar() }
        )
    }
}

// Variants with a caller-supplied top leading view (e.g. a tabs strip
// rendered in place of the title).

public extension AppShellLayout where TopTrailing == EmptyView, BottomBar == EmptyView, WindowToolbar == AppShellEmptyToolbar {
    init(
        sidebarWidth: AppShellSidebarWidth = .default,
        infoMinHeight: CGFloat = 80,
        infoIdealHeight: CGFloat = 140,
        showsInfo: Bool = true,
        @ViewBuilder topLeading: @escaping () -> TopLeading,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder info: @escaping () -> Info
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: infoMinHeight,
            infoIdealHeight: infoIdealHeight,
            showsInfo: showsInfo,
            topLeading: topLeading,
            sidebar: sidebar,
            content: content,
            info: info,
            topTrailing: { EmptyView() },
            bottomBar: { EmptyView() },
            windowToolbar: { AppShellEmptyToolbar() }
        )
    }
}

// Variant with caller-supplied top leading + window toolbar (no info,
// no bottom bar, no top trailing). Used by DesignLab to host its
// tabs in the top bar + actions menu in the window toolbar.
public extension AppShellLayout where TopTrailing == EmptyView, BottomBar == EmptyView, Info == EmptyView {
    init(
        sidebarWidth: AppShellSidebarWidth = .default,
        @ViewBuilder topLeading: @escaping () -> TopLeading,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content,
        @ToolbarContentBuilder windowToolbar: @escaping () -> WindowToolbar
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: 0,
            infoIdealHeight: 0,
            showsInfo: false,
            topLeading: topLeading,
            sidebar: sidebar,
            content: content,
            info: { EmptyView() },
            topTrailing: { EmptyView() },
            bottomBar: { EmptyView() },
            windowToolbar: windowToolbar
        )
    }
}

// Variant with caller-supplied top leading + info pane + window toolbar.
// Used by DesignLab's Gallery tab.
public extension AppShellLayout where TopTrailing == EmptyView, BottomBar == EmptyView {
    init(
        sidebarWidth: AppShellSidebarWidth = .default,
        infoMinHeight: CGFloat = 80,
        infoIdealHeight: CGFloat = 140,
        @ViewBuilder topLeading: @escaping () -> TopLeading,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder info: @escaping () -> Info,
        @ToolbarContentBuilder windowToolbar: @escaping () -> WindowToolbar
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: infoMinHeight,
            infoIdealHeight: infoIdealHeight,
            showsInfo: true,
            topLeading: topLeading,
            sidebar: sidebar,
            content: content,
            info: info,
            topTrailing: { EmptyView() },
            bottomBar: { EmptyView() },
            windowToolbar: windowToolbar
        )
    }
}

public extension AppShellLayout where Info == EmptyView, TopTrailing == EmptyView, BottomBar == EmptyView, WindowToolbar == AppShellEmptyToolbar {
    init(
        sidebarWidth: AppShellSidebarWidth = .default,
        @ViewBuilder topLeading: @escaping () -> TopLeading,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            sidebarWidth: sidebarWidth,
            infoMinHeight: 0,
            infoIdealHeight: 0,
            showsInfo: false,
            topLeading: topLeading,
            sidebar: sidebar,
            content: content,
            info: { EmptyView() },
            topTrailing: { EmptyView() },
            bottomBar: { EmptyView() },
            windowToolbar: { AppShellEmptyToolbar() }
        )
    }
}

/// In-app top bar. Sits above the NavigationSplitView so the chrome is
/// always present even when the macOS window's title bar is hidden
/// (e.g. fullscreen). Leading and trailing slots are caller-provided.
private struct AppShellTopBar<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    static var height: CGFloat { 40 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                leading()
                Spacer()
                trailing()
            }
            .padding(.horizontal, 14)
            .frame(height: Self.height)
            .background(Color(nsColor: .windowBackgroundColor), in: Rectangle())
            Divider()
        }
    }
}

/// Default leading view used by the title-based `AppShellLayout` inits.
/// Public so the generic constraint `TopLeading == AppShellTitle` can be
/// expressed at the call site.
public struct AppShellTitle: View {
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .scaledFont(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
    }
}

/// Concrete empty `ToolbarContent` used as the default for the
/// `windowToolbar` slot. SwiftUI doesn't expose a public empty
/// `ToolbarContent` type, so we define our own — analogous to how
/// `EmptyView` fills empty `View` slots elsewhere in this file.
/// Emits a single `ToolbarItem` containing `EmptyView`; AppKit renders
/// nothing for it.
public struct AppShellEmptyToolbar: ToolbarContent {
    public init() {}
    public var body: some ToolbarContent {
        ToolbarItem(placement: .automatic) { EmptyView() }
    }
}
