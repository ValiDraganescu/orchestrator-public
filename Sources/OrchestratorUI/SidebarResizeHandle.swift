import AppKit
import SwiftUI

/// Makes the sidebar of the enclosing `NavigationSplitView` drag-resizable.
///
/// The split view's own divider is unusable here: with a column width range
/// it would only shrink (and collapse the sidebar past the minimum), never
/// grow. So the caller pins the column with `.navigationSplitViewColumnWidth(width)`
/// and this owns the width: put it in the sidebar (e.g. `.background`), and it
/// installs an AppKit grip *above* the `NSSplitView`, over the divider line.
/// Being on top, the grip wins hit-testing there, so the native divider can
/// never be grabbed.
public struct SidebarResizeHandle: NSViewRepresentable {
    @Binding var width: CGFloat
    let range: ClosedRange<CGFloat>
    let onEnded: () -> Void

    public init(width: Binding<CGFloat>, range: ClosedRange<CGFloat>, onEnded: @escaping () -> Void = {}) {
        self._width = width
        self.range = range
        self.onEnded = onEnded
    }

    public func makeNSView(context: Context) -> SidebarGripProbe {
        let probe = SidebarGripProbe()
        update(probe)
        return probe
    }

    public func updateNSView(_ probe: SidebarGripProbe, context: Context) {
        update(probe)
    }

    public static func dismantleNSView(_ probe: SidebarGripProbe, coordinator: ()) {
        probe.grip.removeFromSuperview()
    }

    private func update(_ probe: SidebarGripProbe) {
        let binding = $width
        let range = range
        probe.grip.currentWidth = { binding.wrappedValue }
        probe.grip.setWidth = { binding.wrappedValue = min(max($0.rounded(), range.lowerBound), range.upperBound) }
        probe.grip.onEnded = onEnded
        probe.grip.reposition()
    }
}

/// Zero-size view inside the sidebar whose only job is to find the
/// `NSSplitView` it lives in and keep the grip installed over its divider.
public final class SidebarGripProbe: NSView {
    let grip = SidebarGripView()

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { grip.removeFromSuperview(); return }
        var view: NSView? = superview
        while let v = view, !(v is NSSplitView) { view = v.superview }
        guard let split = view as? NSSplitView else { return }
        grip.attach(to: split)
    }
}

/// The grip: a 10pt strip centred on the divider, below the toolbar.
public final class SidebarGripView: NSView {
    var currentWidth: () -> CGFloat = { 0 }
    var setWidth: (CGFloat) -> Void = { _ in }
    var onEnded: () -> Void = {}

    private weak var split: NSSplitView?
    private var observers: [NSObjectProtocol] = []
    private var dragStart: (x: CGFloat, width: CGFloat)?

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func attach(to split: NSSplitView) {
        guard self.split !== split || superview == nil, let container = split.superview else { reposition(); return }
        self.split = split
        removeFromSuperview()
        // Above the split view: later siblings are hit-tested first.
        container.addSubview(self, positioned: .above, relativeTo: split)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = ([split] + split.arrangedSubviews.prefix(1)).map { view in
            view.postsFrameChangedNotifications = true
            return NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: view, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.reposition() } }
        }
        reposition()
    }

    func reposition() {
        guard let split, let container = superview, let sidebar = split.arrangedSubviews.first else { return }
        let collapsed = sidebar.isHidden || sidebar.frame.width < 1 || split.isSubviewCollapsed(sidebar)
        isHidden = collapsed
        guard !collapsed else { return }
        var rect = split.convert(
            NSRect(x: sidebar.frame.maxX - 5, y: 0, width: 10, height: split.bounds.height), to: container)
        // Stay below the toolbar so its buttons near the edge keep working.
        if let window = container.window {
            let content = container.convert(window.contentLayoutRect, from: nil)
            rect = rect.intersection(NSRect(x: rect.minX, y: content.minY, width: rect.width, height: content.height))
        }
        guard frame != rect else { return }
        frame = rect
        window?.invalidateCursorRects(for: self)
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    /// Drag even when the window isn't key, like the system divider.
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func mouseDown(with event: NSEvent) {
        dragStart = (event.locationInWindow.x, currentWidth())
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        setWidth(dragStart.width + event.locationInWindow.x - dragStart.x)
    }

    public override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        onEnded()
    }
}
