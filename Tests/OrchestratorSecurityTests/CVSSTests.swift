import XCTest
@testable import OrchestratorSecurity

final class CVSSTests: XCTestCase {
    /// Published vectors and their NVD base scores.
    func testPublishedVectors() {
        let cases: [(String, Double)] = [
            ("CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:C/C:H/I:H/A:H", 10.0),   // CVE-2021-44228 Log4Shell
            ("CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H", 9.8),    // the common "critical"
            ("CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:N/A:N", 7.5),    // CVE-2014-0160 Heartbleed
            ("CVSS:3.1/AV:N/AC:L/PR:N/UI:R/S:C/C:L/I:L/A:N", 6.1),    // spec §3.x XSS example (CVE-2013-1937)
            ("CVSS:3.1/AV:N/AC:H/PR:N/UI:R/S:U/C:H/I:H/A:N", 6.8),    // GHSA-c76h-2ccp-4975 (undici)
            ("CVSS:3.1/AV:N/AC:H/PR:N/UI:R/S:U/C:H/I:N/A:N", 5.3),    // GHSA-9hjg-9r4m-mvj7 (requests)
            ("CVSS:3.1/AV:L/AC:L/PR:N/UI:R/S:U/C:N/I:N/A:H", 5.5),    // CVE-2024-0727 (openssl)
            ("CVSS:3.1/AV:N/AC:L/PR:L/UI:N/S:C/C:H/I:H/A:H", 9.9),
            ("CVSS:3.1/AV:L/AC:H/PR:H/UI:R/S:U/C:L/I:N/A:N", 1.8),
            ("CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:N", 0.0),
            ("CVSS:3.0/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H", 9.8),
        ]
        for (vector, expected) in cases {
            XCTAssertEqual(CVSS.baseScore(vector: vector), expected, vector)
        }
    }

    func testNonV3VectorsAreNil() {
        XCTAssertNil(CVSS.baseScore(vector: "CVSS:4.0/AV:N/AC:H/AT:P/PR:N/UI:N/VC:H/VI:H/VA:H/SC:N/SI:N/SA:N"))
        XCTAssertNil(CVSS.baseScore(vector: "AV:N/AC:L/Au:N/C:P/I:P/A:P"))
        XCTAssertNil(CVSS.baseScore(vector: "CVSS:3.1/AV:N/AC:L"))
        XCTAssertNil(CVSS.baseScore(vector: "CVSS:3.1/AV:X/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H"))
    }

    func testTemporalMetricsAreIgnored() {
        XCTAssertEqual(CVSS.baseScore(vector: "CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H/E:P/RL:O/RC:C"), 9.8)
    }

    func testRoundUpIsSpecAppendixA() {
        XCTAssertEqual(CVSS.roundUp(4.02), 4.1)
        XCTAssertEqual(CVSS.roundUp(4.00), 4.0)
        XCTAssertEqual(CVSS.roundUp(4.0001), 4.1)
        XCTAssertEqual(CVSS.roundUp(4.000001), 4.0, "floating-point noise below the fifth decimal is not a step up")
    }
}
