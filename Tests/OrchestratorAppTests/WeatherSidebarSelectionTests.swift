import AppKit
import CoreLocation
import OrchestratorWeather
import SwiftUI
import XCTest
@testable import Orchestrator

/// The sidebar's `List(selection:)` must never move the pick by itself
/// (QA 2026-11-17 saw Sfântu Gheorghe become My Location once, as the Lab
/// window became key). The real sidebar in a window, through each step of
/// that session: search, preview, Add, a location fix above the pick, the
/// list taking focus, the window becoming key. The only things that move
/// the pick are a click, an arrow key or type-select in the list.
@MainActor
final class WeatherSidebarSelectionTests: XCTestCase {
    /// Reports itself key (as activation would) without taking the user's focus.
    private final class KeyWindow: NSWindow {
        var key = false
        override var isKeyWindow: Bool { key }
        override var canBecomeKey: Bool { true }
    }

    private func tables(_ view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
    }

    /// Waits until the list shows `rows` rows with `row` selected, then
    /// lets one more run-loop turn pass for any write-back to land.
    private func waitForList(in window: NSWindow, rows: Int, row: Int, _ step: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        func shown() -> NSTableView? {
            tables(window.contentView!).first { $0.numberOfRows == rows && $0.selectedRow == row }
        }
        while shown() == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNotNil(shown(), "\(step): the list shows \(rows) rows with row \(row) picked", file: file, line: line)
    }

    func testThePickStaysThroughSearchAddLocationFocusAndActivation() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orc-weather-sel-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let (seededStore, defaults) = try WeatherTabFixture.store(seeded: true, scratch: scratch)
        _ = seededStore
        // The same places, but My Location not found yet, and a fix we hand out.
        defaults.removeObject(forKey: "WeatherCurrentPlace")
        var fix: WeatherLocationFix = .unavailable
        let store = WeatherStore(defaults: defaults, directory: scratch, locate: { fix }, fetches: false)
        let saved = WeatherTabFixture.saved.count
        let ui = WeatherTabUIState()
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil }
        window.contentView = NSHostingView(rootView: WeatherSidebar(store: store, ui: ui).frame(width: 300, height: 900))
        window.orderFront(nil)
        store.selectedID = "sfantu"
        let sfantu = WeatherTabFixture.saved.firstIndex { $0.id == "sfantu" }!
        waitForList(in: window, rows: saved, row: sfantu, "start")

        // Search, preview, Add (picks the new place), the search cleared.
        ui.query = "Salz"
        let salzburg = WeatherTabFixture.place(WeatherTabFixture.salzburg)
        ui.preview = WeatherPreview(place: salzburg, forecast: try WeatherTabFixture.decodedForecast(WeatherTabFixture.salzburg))
        store.add(salzburg, forecast: ui.preview?.forecast)
        ui.preview = nil
        ui.query = ""
        waitForList(in: window, rows: saved + 1, row: saved, "after Add")
        XCTAssertEqual(store.selectedID, "salzburg")

        // My Location found: a row appears above the pick.
        fix = .located(CLLocation(latitude: 44.4268, longitude: 26.1025))
        await store.refreshAll()
        waitForList(in: window, rows: saved + 2, row: saved + 1, "location found")
        XCTAssertEqual(store.selectedID, "salzburg")

        // The list takes focus, then the window becomes key.
        let list = try XCTUnwrap(tables(window.contentView!).first)
        window.makeFirstResponder(list)
        window.key = true
        window.becomeKey()
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        waitForList(in: window, rows: saved + 2, row: saved + 1, "window key")
        XCTAssertEqual(store.selectedID, "salzburg")

        // My Location refused: its row goes, the pick stays.
        fix = .denied
        await store.refreshAll()
        waitForList(in: window, rows: saved + 1, row: saved, "location refused")
        XCTAssertEqual(store.selectedID, "salzburg")
    }

    func testTypeSelectInTheListIsWhatPicksMyLocation() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("orc-weather-sel-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let (store, _) = try WeatherTabFixture.store(seeded: true, scratch: scratch)
        store.selectedID = "sfantu"
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil }
        window.contentView = NSHostingView(rootView: WeatherSidebar(store: store, ui: WeatherTabUIState()).frame(width: 300, height: 900))
        window.orderFront(nil)
        let rows = WeatherTabFixture.saved.count + 1
        waitForList(in: window, rows: rows, row: rows - 2, "start")   // Sfântu is the fifth saved place
        let list = try XCTUnwrap(tables(window.contentView!).first)
        window.makeFirstResponder(list)
        let m = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                               context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46))
        list.keyDown(with: m)
        waitForList(in: window, rows: rows, row: 0, "typed m")
        XCTAssertEqual(store.selectedID, WeatherPlace.currentID, "a typed letter picks the first row whose name starts with it: My Location")
    }
}
