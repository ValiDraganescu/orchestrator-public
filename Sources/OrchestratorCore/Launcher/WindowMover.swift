import AppKit
import ApplicationServices

/// Moves another app's front window through Accessibility. Every call to
/// the other app runs on our own queue with a one second limit, never on
/// main: an app that hangs would hang us with it.
public enum WindowMover {
    public enum Outcome: Sendable, Equatable {
        case moved
        /// Accessibility permission is missing.
        case notTrusted
        case noWindow
        /// The app refused the new frame, or the command needs a second display.
        case refused
    }

    private static let queue = DispatchQueue(label: "launcher.windows", qos: .userInteractive)
    /// Per app: the frame before our first move and the one we set last,
    /// so Restore goes back past a row of layouts. Touched only on `queue`.
    nonisolated(unsafe) private static var history: [pid_t: (before: CGRect, after: CGRect)] = [:]

    public static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system's "allow in Accessibility" prompt once.
    public static func askForTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// The visible frames of the displays, left to right, in Accessibility
    /// coordinates. Read on main (`NSScreen`).
    @MainActor
    public static func screens() -> [CGRect] {
        guard let primary = NSScreen.screens.first else { return [] }
        let height = primary.frame.height
        return NSScreen.screens
            .map { s in CGRect(x: s.visibleFrame.minX, y: height - s.visibleFrame.maxY, width: s.visibleFrame.width, height: s.visibleFrame.height) }
            .sorted { $0.minX != $1.minX ? $0.minX < $1.minX : $0.minY < $1.minY }
    }

    /// Never for our own pid: Accessibility answers a process's question
    /// about itself on the asking thread, and AppKit traps off main
    /// (crashed the Lab, 2026-12-02). Our windows move as `NSWindow`s.
    public static func run(_ command: WindowCommand, pid: pid_t, screens: [CGRect]) async -> Outcome {
        guard pid != getpid() else { return .refused }
        guard isTrusted else { return .notTrusted }
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: apply(command, pid: pid, screens: screens)) }
        }
    }

    private static func apply(_ command: WindowCommand, pid: pid_t, screens: [CGRect]) -> Outcome {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else { return .noWindow }
        AXUIElementSetMessagingTimeout(window, 1)

        if command == .toggleFullscreen {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value)
            let on = (value as? Bool) ?? false
            let status = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, (!on) as CFBoolean)
            return status == .success ? .moved : .refused
        }
        guard let current = frame(of: window) else { return .noWindow }
        if command == .restore {
            guard let saved = history[pid] else { return .refused }
            history[pid] = nil
            return set(saved.before, on: window) ? .moved : .refused
        }
        guard let target = WindowLayout.target(command, window: current, screens: screens) else { return .refused }
        guard set(target, on: window) else { return .refused }
        // A window with a minimum size bigger than the layout: back inside the screen.
        // Checked twice: some apps put their minimum back a moment after the move.
        for wait in [0, 120_000] as [useconds_t] {
            if wait > 0 { usleep(wait) }
            if let actual = frame(of: window), let inside = WindowLayout.pulledInside(actual, target: target, screens: screens) {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, point(inside.origin))
            }
        }
        let before = history[pid].flatMap { WindowLayout.near($0.after, current) ? $0.before : nil } ?? current
        history[pid] = (before, frame(of: window) ?? target)
        return .moved
    }

    private static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &s) == .success,
              let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &origin)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    private static func point(_ p: CGPoint) -> AXValue {
        var p = p
        return AXValueCreate(.cgPoint, &p)!
    }

    /// Size, position, size: a window can't grow past the screen edge it
    /// sits against, so the first size may be cut and the second lands.
    private static func set(_ rect: CGRect, on window: AXUIElement) -> Bool {
        var origin = rect.origin, size = rect.size
        guard let p = AXValueCreate(.cgPoint, &origin), let s = AXValueCreate(.cgSize, &size) else { return false }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
        let sized = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
        return moved == .success || sized == .success
    }
}
