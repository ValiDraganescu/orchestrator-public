import AppKit
import ColorSync
import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// A connected display, as the Notes tab names it.
struct DisplayInfo: Identifiable, Hashable {
    /// The display's UUID — stable across reboots and reconnects, unlike
    /// its `CGDirectDisplayID`.
    let id: String
    let displayID: CGDirectDisplayID
    let name: String
    /// Global AppKit coordinates.
    let frame: CGRect
    let pixelWidth: Int
    let pixelHeight: Int

    var resolution: String { "\(pixelWidth)×\(pixelHeight)" }

    /// Connected displays, left to right (then top to bottom).
    static func connected() -> [DisplayInfo] {
        NSScreen.screens.compactMap { screen -> DisplayInfo? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let displayID = CGDirectDisplayID(number.uint32Value)
            guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
                  let uuid = CFUUIDCreateString(nil, cfUUID) as String? else { return nil }
            let scale = screen.backingScaleFactor
            return DisplayInfo(
                id: uuid,
                displayID: displayID,
                name: screen.localizedName,
                frame: screen.frame,
                pixelWidth: Int(screen.frame.width * scale),
                pixelHeight: Int(screen.frame.height * scale)
            )
        }
        .sorted { ($0.frame.minX, -$0.frame.maxY) < ($1.frame.minX, -$1.frame.maxY) }
    }
}

/// Which physical display the user calls "monitor 1", "monitor 2", … —
/// what "screenshot 2" captures. Persisted by display UUID in
/// `UserDefaults` (`notesMonitorAssignments`); a display that is not in
/// any slot fills the first free one (left to right), so a fresh install
/// numbers monitors in reading order until the user says otherwise.
@MainActor
final class MonitorAssignments: ObservableObject {
    static let shared = MonitorAssignments()

    struct Slot: Codable, Equatable {
        var uuid: String
        /// Last seen name, for "Monitor 2 (DELL U2720Q) isn't connected".
        var name: String
    }

    @Published private(set) var displays: [DisplayInfo] = []
    /// Index 0 = monitor 1; nil = not set.
    @Published private(set) var slots: [Slot?] = []

    private static let defaultsKey = "notesMonitorAssignments"
    private var screenObserver: NSObjectProtocol?
    private var identifyPanels: [NSPanel] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([Slot?].self, from: data) {
            slots = saved
        }
        refresh()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Rows the settings show: at least two, one per display.
    var slotCount: Int { max(2, displays.count, slots.count) }

    func refresh() {
        displays = DisplayInfo.connected()
        var updated = slots
        for display in displays {
            if let i = updated.firstIndex(where: { $0?.uuid == display.id }) {
                updated[i]?.name = display.name
            } else if let free = updated.firstIndex(where: { $0 == nil }) {
                updated[free] = Slot(uuid: display.id, name: display.name)
            } else {
                updated.append(Slot(uuid: display.id, name: display.name))
            }
        }
        setSlots(updated)
    }

    /// The display currently connected as monitor `n`, if any.
    func display(forMonitor n: Int) -> DisplayInfo? {
        guard n >= 1, n <= slots.count, let slot = slots[n - 1] else { return nil }
        return displays.first { $0.id == slot.uuid }
    }

    /// Resolve "screenshot n", or say why it can't be taken.
    func resolve(monitor n: Int) -> Result<DisplayInfo, NoteCaptureError> {
        if let display = display(forMonitor: n) { return .success(display) }
        if n >= 1, n <= slots.count, let slot = slots[n - 1] {
            return .failure(NoteCaptureError("Monitor \(n) (\(slot.name)) isn't connected — pick another display for it in Notes → Monitors."))
        }
        return .failure(NoteCaptureError("There is no monitor \(n) — assign one in Notes → Monitors."))
    }

    /// The display under the mouse pointer (a bare "screenshot").
    func displayUnderPointer() -> DisplayInfo? {
        let mouse = NSEvent.mouseLocation
        return displays.first { NSMouseInRect(mouse, $0.frame, false) } ?? displays.first
    }

    /// Make `displayID` monitor `n`. The monitor it was before (if any)
    /// takes `n`'s old display, so every display keeps one number.
    func assign(monitor n: Int, to displayUUID: String) {
        guard n >= 1, let display = displays.first(where: { $0.id == displayUUID }) else { return }
        var updated = slots
        while updated.count < n { updated.append(nil) }
        let previous = updated[n - 1]
        if let other = updated.firstIndex(where: { $0?.uuid == displayUUID }), other != n - 1 {
            updated[other] = previous
        }
        updated[n - 1] = Slot(uuid: display.id, name: display.name)
        setSlots(updated)
    }

    /// The monitor number a display answers to.
    func monitorNumber(of display: DisplayInfo) -> Int? {
        slots.firstIndex { $0?.uuid == display.id }.map { $0 + 1 }
    }

    private func setSlots(_ updated: [Slot?]) {
        var trimmed = updated
        while let last = trimmed.last, last == nil { trimmed.removeLast() }
        guard trimmed != slots else { return }
        slots = trimmed
        if let data = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    // MARK: - Identify

    /// Flash each display's monitor number on it for a few seconds.
    func identify() {
        refresh()
        identifyPanels.forEach { $0.orderOut(nil) }
        identifyPanels = displays.map { display in
            let size = NSSize(width: 340, height: 220)
            let origin = NSPoint(x: display.frame.midX - size.width / 2, y: display.frame.midY - size.height / 2)
            let panel = NSPanel(
                contentRect: NSRect(origin: origin, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents = true
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.contentView = NSHostingView(rootView: IdentifyBadge(number: monitorNumber(of: display), display: display))
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            panel.orderFrontRegardless()
            return panel
        }
        let shown = identifyPanels
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            shown.forEach { $0.orderOut(nil) }
            self?.identifyPanels.removeAll { panel in shown.contains { $0 === panel } }
        }
    }
}

/// Why a screenshot could not be taken; the message is shown as is.
struct NoteCaptureError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The big number `identify()` puts on each display.
private struct IdentifyBadge: View {
    let number: Int?
    let display: DisplayInfo

    var body: some View {
        VStack(spacing: 6) {
            Text(number.map(String.init) ?? "–")
                .scaledFont(.system(size: 110, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(number.map { "Monitor \($0)" } ?? "Not assigned")
                .scaledFont(.system(size: 17, weight: .semibold))
            Text("\(display.name) · \(display.resolution)")
                .scaledFont(.system(size: 12))
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Floats over each display: the system's glass.
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}
