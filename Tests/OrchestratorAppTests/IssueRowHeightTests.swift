import AppKit
import OrchestratorProjectDocs
import OrchestratorUI
import SwiftUI
import XCTest
@testable import Orchestrator

/// Every row of Library ▸ Issues has the same height, whatever it holds. Rows whose height followed
/// their content kept the lazy table re-placing them, and on 2026-11-16 that froze the app for good.
@MainActor
final class IssueRowHeightTests: XCTestCase {
    private static let table = """
    | State | Task | Worker | Needs | Done when | Tags |
    |---|---|---|---|---|---|
    | To do | **bare** · Short (Note, CMS) | — | audit | Done. | |
    | To do | **tagged** · A title (Major, CMS) | — | audit | Done. | `severity:major` `effort:medium` `system:invoicing` `system:integrations` `type:bug` `topic:data-loss` `topic:privacy` `needs-clarification` |
    | To do | **long-title-and-area** · \(String(repeating: "A very long title that would wrap ", count: 8)) (Minor, \(String(repeating: "a long area name ", count: 6))) | — | audit | Done. | `severity:minor` `system:api` |
    """

    private func height(_ row: IssueRow, columns: [IssueColumn], width: CGFloat, scale: CGFloat) -> CGFloat {
        let view = IssueRowView(row: row, columns: columns, isSelected: false) {}
            .textScale(scale)
            .frame(width: width)
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    func testEveryRowHasTheSameHeight() throws {
        let rows = IssueTracker.parseTable(Self.table)
        XCTAssertEqual(rows.map(\.id), ["bare", "tagged", "long-title-and-area"])
        XCTAssertEqual(rows[1].tags.count, 8)
        for (width, scale) in [(CGFloat(1400), CGFloat(1)), (1400, 1.4), (900, 1), (640, 1.4)] {
            let columns = IssueColumn.fitting(width, hasTags: true)
            let heights = rows.map { height($0, columns: columns, width: width, scale: scale) }
            XCTAssertEqual(heights[0], (IssueColumn.rowHeight * scale).rounded(.up), accuracy: 1, "w=\(width) scale=\(scale)")
            for (row, value) in zip(rows, heights) {
                XCTAssertEqual(value, heights[0], accuracy: 0.5, "\(row.id) at w=\(width) scale=\(scale): \(heights)")
            }
        }
    }

    func testTagsLeaveOutTheSeverity() {
        XCTAssertEqual(IssueTagChips.shown(["severity:major", "type:bug", "needs-clarification"]), ["type:bug", "needs-clarification"])
    }
}
