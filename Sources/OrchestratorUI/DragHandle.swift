import SwiftUI
import AppKit

/// Direction of the resize affordance. Only `.vertical` is shipped
/// today — the handle resizes the height it's bound to. Horizontal
/// is a future extension by enum.
public enum DragHandleDirection: Sendable {
    case vertical
}

/// Visible drag grip between two stacked panes. Drives a `Binding`
/// to the resized pane's dimension; the caller plugs it into the
/// pane's `.frame(height:)`.
///
/// **Why the gesture uses `.global` coordinate space:** SwiftUI's
/// `DragGesture()` reports `translation` against the gesture's local
/// frame, but that frame moves while you drag (because we're
/// resizing the pane the handle sits in). Each successive event
/// reports translation against a freshly-moved reference — producing
/// visible jitter, and the gesture frequently loses pointer capture
/// mid-drag. Fix: anchor on `value.startLocation.y` in `.global` and
/// the starting height; recompute on each `onChanged`.
///
/// Hit zone is intentionally taller than the visible grip so the
/// affordance is easy to grab. `NSCursor.resizeUpDown` on hover
/// communicates draggability before the user clicks.
public struct DragHandle: View {
    @Binding var height: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let direction: DragHandleDirection

    @State private var hovered = false
    @State private var dragAnchor: (startY: CGFloat, startHeight: CGFloat)?

    public init(
        height: Binding<CGFloat>,
        minHeight: CGFloat,
        maxHeight: CGFloat,
        direction: DragHandleDirection = .vertical
    ) {
        self._height = height
        self.minHeight = minHeight
        self.maxHeight = maxHeight
        self.direction = direction
    }

    public var body: some View {
        ZStack {
            AppShellTokens.gripBackground
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Color.secondary.opacity(hovered ? 0.7 : 0.35))
                .frame(width: 36, height: 3)
        }
        // Generous hit zone: the visible grip is 10pt, but a 10pt
        // strip wedged between two `maxHeight: .infinity` siblings is
        // hard to land a click on, and an adjacent `NSViewRepresentable`
        // (the terminal) can shadow the top edge of the strip in
        // AppKit hit-testing. A 22pt content shape gives the gesture
        // real estate to win.
        .frame(height: 10)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { isHovered in
            hovered = isHovered
            DragHandleLog.log("hover=\(isHovered) height=\(height) min=\(minHeight) max=\(maxHeight)")
            if isHovered {
                NSCursor.resizeUpDown.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if dragAnchor == nil {
                        dragAnchor = (value.startLocation.y, height)
                        DragHandleLog.log("drag begin startY=\(value.startLocation.y) height=\(height) min=\(minHeight) max=\(maxHeight)")
                    }
                    let anchor = dragAnchor!
                    let delta = anchor.startY - value.location.y
                    let newHeight = anchor.startHeight + delta
                    let clamped = min(max(newHeight, minHeight), maxHeight)
                    DragHandleLog.log("drag move locY=\(value.location.y) delta=\(delta) raw=\(newHeight) clamped=\(clamped) [min=\(minHeight) max=\(maxHeight)]")
                    height = clamped
                }
                .onEnded { value in
                    DragHandleLog.log("drag end endY=\(value.location.y) finalHeight=\(height)")
                    dragAnchor = nil
                }
        )
    }
}

/// Lightweight logger for the drag-handle resize affordance. Writes to
/// stderr (visible under `swift run`) and to the app log file
/// `~/Library/Application Support/<bundle>/logs/orchestrator.log` so the
/// trace survives a Finder / `open` launch where launchd swallows
/// stderr. `OrchestratorUI` is a dependency-free leaf package, so it
/// can't reach `OrchestratorCore.LogPath` — the path is recomputed here
/// against the running bundle's name (matching `AppSupportNamespace`).
public enum DragHandleLog {
    private static let fileLock = NSLock()

    private static let logURL: URL? = {
        guard let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { return nil }
        // Mirror OrchestratorShared.AppSupportNamespace: the live app
        // uses "Orchestrator", the test bundle "OrchestratorTest".
        let bundleName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Orchestrator"
        let dir = appSupport
            .appendingPathComponent(bundleName, isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("orchestrator.log")
    }()

    public static func log(_ message: @autoclosure () -> String) {
        let iso = ISO8601DateFormatter().string(from: Date())
        let line = "[Orchestrator] \(iso) [DragHandle] \(message())\n"
        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
        guard let url = logURL else { return }
        fileLock.lock()
        defer { fileLock.unlock() }
        guard let fp = fopen(url.path, "a") else { return }
        fputs(line, fp)
        fclose(fp)
    }
}
