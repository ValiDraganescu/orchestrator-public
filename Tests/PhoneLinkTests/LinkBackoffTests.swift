import XCTest
@testable import OrchestratorCore

final class LinkBackoffTests: XCTestCase {
    /// PRD curve: 1s, 2s, 4s, 8s, 16s, 30s, 30s, 30s — capped at maxSeconds.
    func testCenterDelayCurveMatchesPRD() {
        let r = LinkBackoff()
        XCTAssertEqual(r.centerDelay(attempt: 0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(r.centerDelay(attempt: 1), 2.0, accuracy: 0.0001)
        XCTAssertEqual(r.centerDelay(attempt: 2), 4.0, accuracy: 0.0001)
        XCTAssertEqual(r.centerDelay(attempt: 3), 8.0, accuracy: 0.0001)
        XCTAssertEqual(r.centerDelay(attempt: 4), 16.0, accuracy: 0.0001)
        XCTAssertEqual(r.centerDelay(attempt: 5), 30.0, accuracy: 0.0001)
        XCTAssertEqual(r.centerDelay(attempt: 6), 30.0, accuracy: 0.0001)
        XCTAssertEqual(r.centerDelay(attempt: 99), 30.0, accuracy: 0.0001)
    }

    func testJitterStaysWithinTwentyPercentBand() {
        // Pin the random source to its bounds so we exercise the band edges.
        var lower = LinkBackoff()
        lower.random = { 0.0 } // → multiplier = 1 + (0*2 - 1) * 0.2 = 0.8
        var upper = LinkBackoff()
        upper.random = { 0.999_999 } // → multiplier ≈ 1 + (≈1 - 1) * 0.2 ≈ 1.2
        for attempt in 0..<8 {
            let center = lower.centerDelay(attempt: attempt)
            let lo = lower.delay(attempt: attempt)
            let up = upper.delay(attempt: attempt)
            XCTAssertEqual(lo, center * 0.8, accuracy: 0.0005, "attempt \(attempt) lower bound")
            XCTAssertGreaterThanOrEqual(up, center * 1.199, "attempt \(attempt) upper bound below band: \(up) vs \(center)")
            XCTAssertLessThanOrEqual(up, center * 1.201, "attempt \(attempt) upper bound above band: \(up) vs \(center)")
        }
    }

    func testNegativeAttemptClamped() {
        // Negative attempts are clamped to 0 so a buggy caller doesn't divide
        // the base delay into something tiny.
        let r = LinkBackoff()
        XCTAssertEqual(r.centerDelay(attempt: -3), 1.0, accuracy: 0.0001)
    }
}
