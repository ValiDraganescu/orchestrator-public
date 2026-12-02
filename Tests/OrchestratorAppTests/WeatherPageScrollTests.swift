import AppKit
import OrchestratorWeather
import SwiftUI
import XCTest
@testable import Orchestrator

/// QA 2026-11-17 caught the Lab's first frame after launch scrolled, the
/// hero off screen ("launch-scrolled"); a minute later AX had the scroll
/// at 0 and the hero at the top, and it never came back. The page gets its
/// data in steps at launch (forecast, then warnings, then averages; the
/// window may grow to its saved frame), and each step changes the height
/// above the cards. The page must open, and stay, at the top through all of them.
@MainActor
final class WeatherPageScrollTests: XCTestCase {
    @MainActor
    private final class Feed: ObservableObject {
        @Published var forecast: WeatherForecast?
        @Published var alerts: [WeatherAlert] = []
        @Published var normals: ClimateNormals?
    }

    private struct Page: View {
        @ObservedObject var feed: Feed
        let place: WeatherPlace
        let units: WeatherUnits

        var body: some View {
            WeatherMacPage(place: place, forecast: feed.forecast, failure: nil, units: units,
                           alerts: feed.alerts, normals: feed.normals)
                .id(place.id)
                .environment(\.weatherMapTimeline) { _ in WeatherTabFixture.mapTimeline }
        }
    }

    private func scrollViews(_ view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
    }

    /// The page's vertical scroll (the one whose content is taller than it).
    private func pageScroll(_ window: NSWindow) -> NSScrollView? {
        scrollViews(window.contentView!).first { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 100 }
    }

    private func wait(_ what: String, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(15)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(condition(), what)
    }

    private func assertAtTop(_ window: NSWindow, _ step: String, file: StaticString = #filePath, line: UInt = #line) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(pageScroll(window)?.contentView.bounds.origin.y ?? -1, 0, "\(step): the page is at the top", file: file, line: line)
    }

    func testThePageOpensAndStaysAtTheTopAsItsDataArrives() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orc-weather-scroll-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let (store, _) = try WeatherTabFixture.store(seeded: true, scratch: scratch)
        let place = try XCTUnwrap(store.currentPlace)
        XCTAssertFalse((store.alerts[place.id] ?? []).isEmpty, "the fixture's My Location has warnings")

        let feed = Feed()
        // The saved frame comes after the first layout: start small, grow.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 420), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil }
        window.contentView = NSHostingView(rootView: Page(feed: feed, place: place, units: store.units))
        window.orderFront(nil)

        feed.forecast = store.forecasts[place.id]
        wait("the page lays out") { pageScroll(window) != nil }
        assertAtTop(window, "forecast")

        feed.alerts = store.alerts[place.id] ?? []
        wait("the warnings card lays out") { scrollViews(window.contentView!).count >= 1 }
        assertAtTop(window, "warnings")

        let before = pageScroll(window)?.documentView?.frame.height ?? 0
        window.setContentSize(NSSize(width: 1440, height: 900))
        wait("the page grows with the window") { (pageScroll(window)?.documentView?.frame.height ?? 0) != before }
        assertAtTop(window, "window grown")

        let grown = pageScroll(window)?.documentView?.frame.height ?? 0
        feed.normals = store.normals[place.id]
        wait("the Averages tile lays out") { (pageScroll(window)?.documentView?.frame.height ?? 0) > grown }
        assertAtTop(window, "averages")
    }
}
