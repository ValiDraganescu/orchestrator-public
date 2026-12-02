import AppKit

/// The window's ground is translucent: the desktop's colors come through a
/// behind-window blur, as in the Liquid Glass mockups. The system's own
/// window material (`NSVisualEffectView`, `.behindWindow`, the
/// `.underWindowBackground` material Finder and Terminal use) sits under the
/// SwiftUI content; the window and the hosting view paint no ground of their
/// own. Liquid Glass stays on the chrome above it, and content (terminal,
/// file viewer, lists) sits on opaque sheets so its text keeps its contrast.
@MainActor
enum WindowTranslucency {
    private static let identifier = NSUserInterfaceItemIdentifier("OrchestratorWindowMaterial")

    static func apply(to window: NSWindow) {
        window.isOpaque = false
        window.backgroundColor = .clear
        guard let content = window.contentView, let frame = content.superview else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.clear.cgColor
        guard !frame.subviews.contains(where: { $0.identifier == identifier }) else { return }
        let material = NSVisualEffectView(frame: frame.bounds)
        material.identifier = identifier
        material.autoresizingMask = [.width, .height]
        material.blendingMode = .behindWindow
        material.material = .underWindowBackground
        material.state = .followsWindowActiveState
        frame.addSubview(material, positioned: .below, relativeTo: content)
    }
}
