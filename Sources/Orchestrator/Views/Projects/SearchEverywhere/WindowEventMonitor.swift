import AppKit
import SwiftUI

/// Sees this window's events before anything in it does (a focused
/// terminal, a text field): an `NSEvent` local monitor that lives while the
/// view is in a window and ignores other windows. `handler` returns nil to
/// swallow an event. Zero-size; put it in a `.background`.
struct WindowEventMonitor: NSViewRepresentable {
    let mask: NSEvent.EventTypeMask
    let handler: (NSEvent) -> NSEvent?

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.mask = mask
        view.handler = handler
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handler = handler
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stop()
    }

    final class MonitorView: NSView {
        var mask: NSEvent.EventTypeMask = []
        var handler: ((NSEvent) -> NSEvent?)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                      let handler = self.handler else { return event }
                return handler(event)
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// Two taps of Shift (either one) with nothing in between, JetBrains'
/// Search Everywhere gesture. A tap is a press and release within 350 ms
/// with no other modifier; the second must start within 400 ms of the
/// first ending. Any key or click in between starts over, so typing
/// capitals never triggers it. A class, so feeding it every event never
/// invalidates the view that holds it.
final class DoubleShiftDetector {
    private var pressedAt: TimeInterval?
    private var lastTapAt: TimeInterval?

    /// True when `event` completes a double tap.
    func feed(_ event: NSEvent) -> Bool {
        guard event.type == .flagsChanged, event.keyCode == 56 || event.keyCode == 60 else {
            reset()
            return false
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if flags == .shift {
            if let last = lastTapAt, event.timestamp - last > 0.4 { lastTapAt = nil }
            pressedAt = event.timestamp
            return false
        }
        guard flags.isEmpty, let pressed = pressedAt, event.timestamp - pressed < 0.35 else {
            reset()
            return false
        }
        pressedAt = nil
        if let last = lastTapAt, event.timestamp - last < 0.75 {
            lastTapAt = nil
            return true
        }
        lastTapAt = event.timestamp
        return false
    }

    private func reset() {
        pressedAt = nil
        lastTapAt = nil
    }
}
