import AppKit
import SwiftUI
import XCTest
import OrchestratorUI

/// Counts how often SwiftUI measures it, and with what.
private final class Probe: @unchecked Sendable {
    var proposals: [ProposedViewSize] = []
    var placedIn: CGRect = .zero
}

private struct CountingLayout: Layout {
    let probe: Probe
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        probe.proposals.append(proposal)
        // Like real content: takes what it's offered, and a large ideal size.
        return proposal.replacingUnspecifiedDimensions(by: CGSize(width: 5000, height: 5000))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        probe.placedIn = bounds
    }
}

/// `MinimumSizeBoundary` answers a hosting view's minimum-size question
/// without measuring its content, and still gives the content the whole
/// space: at the window's root and in a `NavigationSplitView` column.
@MainActor
final class MinimumSizeBoundaryTests: XCTestCase {
    func testMinimumComesFromTheLayoutNotTheContent() {
        let probe = Probe()
        let host = NSHostingView(rootView: MinimumSizeBoundary(minWidth: 900, minHeight: 600) {
            CountingLayout(probe: probe) { Color.red }
        })
        XCTAssertEqual(host.fittingSize, NSSize(width: 900, height: 600))
        XCTAssertFalse(probe.proposals.contains { $0.width == 0 || $0.height == 0 }, "the content was measured for the minimum: \(probe.proposals)")
    }

    func testContentGetsTheWholeWindow() {
        let probe = Probe()
        let host = NSHostingView(rootView: MinimumSizeBoundary(minWidth: 900, minHeight: 600) {
            CountingLayout(probe: probe) { Color.red }
        })
        host.frame = NSRect(x: 0, y: 0, width: 1400, height: 1000)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(probe.placedIn.size, CGSize(width: 1400, height: 1000))
    }

    // MARK: NavigationSplitView columns

    /// A split view in a real window, its detail column holding the probe
    /// (behind the boundary or not), laid out, then updated the way a
    /// keystroke updates the Projects detail. Returns how the updates
    /// measured the probe.
    private func splitViewMeasurements(boundary: Bool) -> [ProposedViewSize] {
        let probe = Probe()
        let tick = Tick()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: SplitHarness(probe: probe, tick: tick, boundary: boundary))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()
        // Only what the updates cost from here on.
        probe.proposals = []
        for n in 1...5 {
            tick.value = n
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            window.layoutIfNeeded()
        }
        window.orderOut(nil)
        window.contentView = nil
        return probe.proposals
    }

    func testABoundaryKeepsTheColumnsContentOutOfItsMinimum() {
        // An update may lay the content out again, but only at the column's
        // own width: never at zero (the hosting view's minimum) or at the
        // boundary's minimum (the alignment-guide pass). Usually SwiftUI's
        // size cache answers and the content isn't measured at all.
        let proposals = splitViewMeasurements(boundary: true)
        var widths: Set<CGFloat> = []
        for proposal in proposals {
            if let width = proposal.width { widths.insert(width) }
        }
        XCTAssertLessThanOrEqual(widths.count, 1, "the content was measured at more than the column's width: \(proposals)")
        let minimum: Set<CGFloat> = [0, 360]
        XCTAssertTrue(widths.isDisjoint(with: minimum), "the column's content was measured for its minimum: \(proposals)")
    }
}

@MainActor
private final class Tick: ObservableObject {
    @Published var value = 0
}

private struct SplitHarness: View {
    let probe: Probe
    @ObservedObject var tick: Tick
    let boundary: Bool

    var body: some View {
        NavigationSplitView {
            Text("sidebar")
        } detail: {
            // The update lands inside the measured content, as a
            // keystroke's does inside the Projects layer.
            if boundary {
                MinimumSizeBoundary(minWidth: 360, minHeight: 300) { content }
            } else {
                content
            }
        }
    }

    private var content: some View {
        VStack {
            Text("tick \(tick.value)")
            CountingLayout(probe: probe) { Color.red }
        }
    }
}
