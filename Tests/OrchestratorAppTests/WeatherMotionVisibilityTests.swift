import AppKit
import OrchestratorWeather
import XCTest
@testable import Orchestrator

/// The Weather tab stays mounted under the other tabs (one ZStack), so its moving weather must
/// stop while the tab is hidden and run again when it comes back.
@MainActor
final class WeatherMotionVisibilityTests: XCTestCase {
    func testPausesAndHidesWhileItsScreenIsHiddenAndRunsWhenShown() {
        let rain = PrecipitationEmitterLayer()
        rain.configure(.rain(heavy: true))
        for layer in [rain, LightningFlashLayer(), CloudDriftLayer()] as [WeatherMotionLayer] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let view = WeatherMotionNSView(layer)
            window.contentView = view
            let name = String(describing: type(of: layer))

            view.setShown(true)
            XCTAssertTrue(layer.isRunning, name)
            XCTAssertFalse(layer.isHidden, name)

            view.setShown(false)
            XCTAssertFalse(layer.isRunning, "a hidden tab's weather stops its clock: \(name)")
            XCTAssertEqual(layer.speed, 0, name)
            XCTAssertTrue(layer.isHidden, "and is not drawn: \(name)")

            view.setShown(true)
            XCTAssertTrue(layer.isRunning, name)
            XCTAssertEqual(layer.speed, 1, name)
            XCTAssertFalse(layer.isHidden, name)

            window.contentView = nil
            XCTAssertFalse(layer.isRunning, "out of the window, it stops: \(name)")
        }
    }
}
