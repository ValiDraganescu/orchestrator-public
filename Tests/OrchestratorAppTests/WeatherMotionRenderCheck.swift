import AppKit
import OrchestratorUI
import OrchestratorWeather
import QuartzCore
import SwiftUI
import XCTest
@testable import Orchestrator

/// A look at the Weather tab's moving weather: the real shared
/// `WeatherSceneView` with the Mac's Core Animation motion
/// (`WeatherSceneMotion.mac`), and a measurement of what it costs the main thread.
///
/// Opt-in. It writes `motion-<kind>-<width>-<theme>.png` for heavy rain,
/// drizzle, snow, an overcast and a scattered cloud deck and a storm flash at
/// 900 and 1440 pt, light and dark, and `motion-report.txt` with the
/// main-thread numbers:
///
///     ORC_WEATHER_MOTION_SHOTS_OUT=<folder for the PNGs> ORCHESTRATOR_APP_SUPPORT_NAMESPACE=OrchestratorTest \
///     swift test --filter WeatherMotionRenderCheck
///
/// The pictures are the window server's (`captureWindow`), not `cacheDisplay`:
/// a view snapshot draws the model layer tree, which has no emitter particles
/// and no animation in it. The capture shows the real view as the app hosts
/// it, at real time.
@MainActor
final class WeatherMotionRenderCheck: XCTestCase {
    private struct Shot {
        let kind: String
        let scene: SceneContext
    }

    private static func autumn(_ kind: WeatherCondition.Kind) -> SceneContext {
        SceneContext(season: .autumn, phase: .day, kind: kind, snowyGround: false)
    }

    private static let shots: [Shot] = [
        Shot(kind: "rain-heavy", scene: autumn(.rain)),
        Shot(kind: "drizzle", scene: autumn(.drizzle)),
        Shot(kind: "snow", scene: SceneContext(season: .winter, phase: .day, kind: .snow, snowyGround: true)),
        // Clouds drift over a clear-sky painting only (a weather painting carries its sky):
        // WMO 3, "overcast", is the broken deck over the clear painting.
        Shot(kind: "overcast", scene: autumn(.cloudy)),
        Shot(kind: "scattered", scene: autumn(.partlyCloudy)),
        Shot(kind: "storm", scene: autumn(.thunder)),
    ]

    private static let sizes: [CGSize] = [CGSize(width: 900, height: 700), CGSize(width: 1440, height: 900)]

    func testRendersTheMovingWeather() async throws {
        guard let out = ProcessInfo.processInfo.environment["ORC_WEATHER_MOTION_SHOTS_OUT"] else {
            throw XCTSkip("set ORC_WEATHER_MOTION_SHOTS_OUT")
        }
        let folder = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var report: [String] = []
        for shot in Self.shots {
            for size in Self.sizes {
                for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let png = try await render(shot.scene, size: size, appearance: appearance)
                    let file = folder.appendingPathComponent("motion-\(shot.kind)-\(Int(size.width))-\(theme).png")
                    try png.write(to: file)
                    report.append("shot \(file.lastPathComponent)")
                }
            }
        }
        report.append(timeCloudDrawing())
        report += try await measureMainThread(Self.autumn(.thunder), name: "storm (rain + flash)")
        report += try await measureMainThread(Self.autumn(.cloudy), name: "overcast (cloud drift)")
        try report.joined(separator: "\n").appending("\n").write(to: folder.appendingPathComponent("motion-report.txt"), atomically: true, encoding: .utf8)
        report.forEach { print("weather-motion: \($0)") }
    }

    // MARK: Pictures

    private func host(_ view: some View, size: CGSize, appearance: NSAppearance.Name = .aqua) -> NSWindow {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        return window
    }

    /// The real scene in a window kept off every screen, captured through the
    /// window server once the emitters have filled (a view snapshot,
    /// `cacheDisplay`, draws the model layer tree: no particles, no animation).
    private func render(_ scene: SceneContext, size: CGSize, appearance: NSAppearance.Name) async throws -> Data {
        let window = host(WeatherSceneView(context: scene).environment(\.weatherSceneMotion, .mac), size: size, appearance: appearance)
        defer { window.orderOut(nil) }
        // Rain crosses the pane in under a second; the emitters start prefilled, this lets them settle.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let views = Self.findAll(WeatherMotionNSView.self, in: try XCTUnwrap(window.contentView))
        if let layer = views.lazy.compactMap({ $0.motionLayer as? LightningFlashLayer }).first {
            // Stop the clock on the first flash, 40 ms in (its brightest step).
            let flash = try XCTUnwrap(layer.flash.animation(forKey: LightningFlashLayer.flashKey))
            let peak = flash.beginTime + LightningFlashLayer.firstFlash + 0.04
            while layer.convertTime(CACurrentMediaTime(), from: nil) < peak - 0.02 { try await Task.sleep(nanoseconds: 5_000_000) }
            layer.setRunning(false)
            layer.timeOffset = peak
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        let cg = try XCTUnwrap(Self.captureWindow(window.windowNumber), "the window server gave no image")
        return try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
    }

    /// `CGWindowListCreateImage` is unavailable to Swift since macOS 15, but still there; a
    /// process may capture its own windows without the screen-recording permission.
    private static func captureWindow(_ number: Int) -> CGImage? {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: Create.self)
        // kCGWindowListOptionIncludingWindow, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution
        return create(.null, 1 << 3, UInt32(number), 1 << 0 | 1 << 3)?.takeRetainedValue()
    }

    /// How long one drawing of the shared `CloudBank` takes on main (once per settled size).
    private func timeCloudDrawing() -> String {
        // A 1440 pt pane fills a 1:2 painting 2880 pt tall: the deck is drawn at that size.
        let deck = CloudDriftLayer.Deck(density: .overcast, light: .white, shade: .gray, drifts: true)
        let size = CGSize(width: 1440, height: 2880)
        _ = CloudDriftLayer.render(deck, size: size)
        let start = CACurrentMediaTime()
        let image = CloudDriftLayer.render(deck, size: size)
        // The pixels themselves, in case the image is drawn lazily.
        let bytes = image?.dataProvider?.data.map(CFDataGetLength) ?? 0
        let ms = (CACurrentMediaTime() - start) * 1000
        XCTAssertNotNil(image)
        return String(format: "cloud deck drawn once at 1440 x 2880 pt in %.1f ms (%d x %d px, %d bytes)", ms, image?.width ?? 0, image?.height ?? 0, bytes)
    }

    // MARK: The main thread

    /// Hosts the scene with its motion running in a window off every screen
    /// and measures the main thread's CPU time and how often SwiftUI
    /// re-evaluated the root's body or updated a motion view.
    private func measureMainThread(_ scene: SceneContext, name: String) async throws -> [String] {
        let probe = MotionProbe()
        let window = host(ProbeRoot(probe: probe, scene: scene), size: CGSize(width: 1440, height: 900))
        defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds: 1_500_000_000)

        let views = Self.findAll(WeatherMotionNSView.self, in: try XCTUnwrap(window.contentView))
        XCTAssertFalse(views.isEmpty, name)
        XCTAssertTrue(views.allSatisfy { $0.motionLayer.isRunning }, "animating while shown: \(name)")
        let updates = { views.reduce(0) { $0 + $1.updates } }
        let bodies0 = probe.bodies, updates0 = updates()
        let cpu0 = Self.mainCPU(), wall0 = CACurrentMediaTime()
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let cpu = Self.mainCPU() - cpu0, wall = CACurrentMediaTime() - wall0
        let shownLine = String(format: "%@, shown: main thread %.2f %% busy over %.1f s, %d body evaluations, %d updateNSView calls",
                               name, cpu / wall * 100, wall, probe.bodies - bodies0, updates() - updates0)
        XCTAssertEqual(probe.bodies - bodies0, 0, "no body evaluation per frame: \(name)")
        XCTAssertEqual(updates() - updates0, 0, "no representable update per frame: \(name)")
        XCTAssertLessThan(cpu / wall, 0.02, shownLine)

        probe.shown = false
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(views.allSatisfy { !$0.motionLayer.isRunning && $0.motionLayer.isHidden }, "paused and hidden while the screen is hidden: \(name)")
        let cpu1 = Self.mainCPU(), wall1 = CACurrentMediaTime()
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let hiddenLine = String(format: "%@, screen hidden: main thread %.2f %% busy over %.1f s, layers paused and hidden",
                                name, (Self.mainCPU() - cpu1) / (CACurrentMediaTime() - wall1) * 100, CACurrentMediaTime() - wall1)
        probe.shown = true
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(views.allSatisfy { $0.motionLayer.isRunning }, "runs again when shown: \(name)")
        return [shownLine, hiddenLine]
    }

    private static func findAll<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { findAll(type, in: $0) }
    }

    /// CPU time of the calling thread (the test runs on the main actor: the main thread).
    private static func mainCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(mach_thread_self(), thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds + info.system_time.seconds)
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1e6
    }
}

@MainActor
private final class MotionProbe: ObservableObject {
    @Published var shown = true
    var bodies = 0
}

private struct ProbeRoot: View {
    @ObservedObject var probe: MotionProbe
    let scene: SceneContext

    var body: some View {
        probe.bodies += 1
        return WeatherSceneView(context: scene)
            .environment(\.weatherSceneMotion, .mac)
            .environment(\.screenIsShown, probe.shown)
    }
}
