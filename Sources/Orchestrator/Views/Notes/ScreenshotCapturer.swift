import AppKit
import ImageIO
import OrchestratorCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Full-display screenshots for notes, through ScreenCaptureKit (the
/// `CGDisplayCreateImage` family is obsoleted on macOS 15+). Needs the
/// Screen Recording permission; the first refusal triggers the system
/// prompt and is reported, never retried silently.
enum ScreenshotCapturer {
    /// Capture `display` at native resolution into a PNG at `url`,
    /// leaving out the windows in `excluding` (the voice HUD bubble).
    static func capture(_ display: DisplayInfo, to url: URL, excluding windowIDs: Set<CGWindowID>) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            throw NoteCaptureError("Orchestrator needs the Screen Recording permission: System Settings → Privacy & Security → Screen & System Audio Recording → Orchestrator. macOS may ask you to reopen Orchestrator afterwards.")
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw NoteCaptureError("Screen capture is unavailable: \(error.localizedDescription)")
        }
        guard let scDisplay = content.displays.first(where: { $0.displayID == display.displayID }) else {
            throw NoteCaptureError("\(display.name) disappeared before it could be captured.")
        }
        let excluded = content.windows.filter { windowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.captureResolution = .best
        config.showsCursor = false
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw NoteCaptureError("Capturing \(display.name) failed: \(error.localizedDescription)")
        }
        try await Task.detached(priority: .userInitiated) {
            try writePNG(image, to: url)
        }.value
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NoteCaptureError("Could not create \(url.lastPathComponent).")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NoteCaptureError("Could not write \(url.path).")
        }
    }
}
