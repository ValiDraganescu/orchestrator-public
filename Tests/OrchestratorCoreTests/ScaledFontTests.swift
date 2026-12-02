import Foundation
import XCTest

/// Guards the app-wide text scale (⇧⌘+ / ⇧⌘−): a plain `.font(...)` ignores
/// it, so app views size text with `.scaledFont(...)` (`OrchestratorUI/TextScale.swift`).
final class ScaledFontTests: XCTestCase {
    /// Text drawn into a `Canvas` and measured against tile sizes; it scales
    /// with the tiles, not the app's text.
    private let allowed: Set<String> = [
        "Sources/Orchestrator/Views/Projects/Treemap/TreemapCanvas.swift",
        "Sources/OrchestratorUI/TextScale.swift",
    ]

    func testAppViewsUseScaledFont() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var offenders: [String] = []
        var scanned = 0
        for dir in ["Sources/Orchestrator", "Sources/OrchestratorUI", "Sources/OrchestratorWeather"] {
            let base = root.appendingPathComponent(dir)
            guard let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in files where url.pathExtension == "swift" {
                let rel = String(url.path.dropFirst(root.path.count + 1))
                guard !allowed.contains(rel) else { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                scanned += 1
                for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let code = line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                    if code.contains(".font(") { offenders.append("\(rel):\(i + 1)") }
                }
            }
        }
        XCTAssertGreaterThan(scanned, 50, "source scan found no files — wrong repo root?")
        XCTAssertEqual(offenders, [], "Use .scaledFont(...) so the text follows ⇧⌘+ / ⇧⌘−")
    }
}
