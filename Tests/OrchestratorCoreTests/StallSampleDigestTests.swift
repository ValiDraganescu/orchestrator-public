import XCTest
@testable import OrchestratorCore

final class StallSampleDigestTests: XCTestCase {
    /// Shape of a real `/usr/bin/sample` call graph (Oct 2026 GitMarks stall), trimmed.
    private let sample = """
    Call graph:
        10 Thread_23182100   DispatchQueue_1: com.apple.main-thread  (serial)
        + 10 start  (in dyld) + 7184  [0x18f0d9d54]
        + ! 10 Orchestrator_main  (in Orchestrator) + 64  [0x104c75f98]  OrchestratorApp.swift:0
        + !   10 RunCurrentEventLoopInMode  (in HIToolbox) + 316  [0x19c07d790]
        + !     7 __CFRunLoopDoObservers  (in CoreFoundation) + 648  [0x18f541d54]
        + !     : 6 protocol witness for static Equatable.== infix(_:_:) in conformance GitMarks  (in Orchestrator) + 60  [0x104bb04fc]  /<compiler-generated>:0
        + !     : | 6 specialized static Dictionary<>.== infix(_:_:)  (in Orchestrator) + 276  [0x104bb02a0]  /<compiler-generated>:0
        + !     : |   4 _stringCompareSlow(_:_:expecting:)  (in libswiftCore.dylib) + 88  [0x1a2baf134]
        + !     : 1 AG::Graph::propagate_dirty(AG::AttributeID)  (in AttributeGraph) + 452  [0x1c4dca554]
        + !     3 __CFRunLoopServiceMachPort  (in CoreFoundation) + 160  [0x18f542bb0]
        + !       3 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x18f460c34]
        5 Thread_23182200
        + 5 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18f4a0b80]
    """

    func testNamesTheAppFramesAndIdleShare() throws {
        let digest = try XCTUnwrap(StallSampleDigest.parse(sample))
        XCTAssertEqual(digest.mainSamples, 10)
        XCTAssertEqual(digest.idle, 3)
        XCTAssertEqual(digest.appFrames.first?.name, "protocol witness for static Equatable.== infix(_:_:) in conformance GitMarks")
        XCTAssertEqual(digest.appFrames.first?.count, 6)
        XCTAssertFalse(digest.appFrames.contains { $0.name.hasPrefix("Orchestrator_main") })
        XCTAssertEqual(digest.leaves.first?.name, "_stringCompareSlow(_:_:expecting:)")
        XCTAssertEqual(digest.leaves.first?.count, 4)
        XCTAssertTrue(digest.line.hasPrefix("stall-top main=10 idle=3 (30%) | app: 6 protocol witness"))
    }

    func testMainThreadLabelledByName() throws {
        let renamed = sample.replacingOccurrences(of: "Thread_23182100   DispatchQueue_1: com.apple.main-thread  (serial)", with: "Thread_35129159: Main Thread   DispatchQueue_<multiple>")
        let digest = try XCTUnwrap(StallSampleDigest.parse(renamed))
        XCTAssertEqual(digest.mainSamples, 10)
        XCTAssertEqual(digest.appFrames.first?.count, 6)
    }

    func testNoMainThreadIsNil() {
        XCTAssertNil(StallSampleDigest.parse("Call graph:\n    5 Thread_1\n"))
    }

    func testSpansLineSortsSlowestFirst() {
        let line = InputLagMonitor.spansLine(["a": [1, 2], "ui.tab": [800, 40]])
        XCTAssertEqual(line, "spans 60s ui.tab n=2 p50=800 p95=800 max=800ms ; a n=2 p50=2 p95=2 max=2ms")
    }
}
