import Foundation
import XCTest
@testable import OrchestratorCore

/// Guards the input-lag fix: a looping SwiftUI animation re-renders on the
/// main thread every frame and blocks on the render server, so typing
/// lags while it's on screen. Loop in Core Animation (`CASymbol`) instead.
final class NoPerFrameAnimationTests: XCTestCase {
    /// Transient indicators (shown only while loading / recording).
    private let allowed: Set<String> = [
        "Sources/OrchestratorUI/Skeleton.swift",
        "Sources/Orchestrator/Views/Notes/NoteDetailView.swift",
    ]

    func testNoLoopingSwiftUIAnimations() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var offenders: [String] = []
        var scanned = 0
        for dir in ["Sources/Orchestrator", "Sources/OrchestratorUI"] {
            let base = root.appendingPathComponent(dir)
            guard let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in files where url.pathExtension == "swift" {
                let rel = String(url.path.dropFirst(root.path.count + 1))
                guard !allowed.contains(rel) else { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                scanned += 1
                for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                    if code.contains("options: .repeating") || code.contains("repeatForever") {
                        offenders.append("\(rel):\(i + 1)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(scanned, 50, "source scan found no files — wrong repo root?")
        XCTAssertEqual(offenders, [], "Looping SwiftUI animation — use CASymbol / Core Animation")
    }

    /// The weather code shared with the iPhone (`Sources/OrchestratorWeather`)
    /// draws still scenes only: the iPhone's per-frame layers
    /// (`TimelineView(.animation)`) stay in its own folder, and the Mac moves
    /// its weather in Core Animation (weather-tab decision D10).
    func testSharedWeatherCodeHasNoPerFrameViews() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let base = root.appendingPathComponent("Sources/OrchestratorWeather")
        var offenders: [String] = []
        var scanned = 0
        for case let url as URL in FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)!
        where url.pathExtension == "swift" {
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                if code.contains("TimelineView(.animation") || code.contains("repeatForever")
                    || code.contains("options: .repeating") {
                    offenders.append("\(url.lastPathComponent):\(i + 1)")
                }
            }
        }
        XCTAssertGreaterThan(scanned, 20, "source scan found no weather files — wrong repo root?")
        XCTAssertEqual(offenders, [], "Per-frame SwiftUI animation in the shared weather code")
    }

    func testStatsFormatting() {
        XCTAssertEqual(InputLagMonitor.stats([]), "-")
        XCTAssertEqual(InputLagMonitor.stats([1, 2, 3, 4, 100]), "p50=3 p95=100 max=100ms")
    }
}
