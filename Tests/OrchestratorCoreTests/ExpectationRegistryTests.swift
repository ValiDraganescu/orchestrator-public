import XCTest
@testable import OrchestratorCore

/// Behavioural tests for `ExpectationRegistry` — the pure substring matcher
/// over an ANSI-stripped rolling buffer (PRD_17).
///
/// These cover the eight cases in PRD_17 "Testing Decisions" §1–8: the
/// ANSI-strip golden test against real `claude` startup bytes, fresh-only
/// scan semantics, the `.continue` / `.done` lifecycle, token / bulk
/// cancellation, ring-buffer wraparound, and the no-expectation gate.
final class ExpectationRegistryTests: XCTestCase {

    /// Convenience: feed a `String`'s UTF-8 through `ingest` as one burst.
    private func ingest(_ text: String, into registry: ExpectationRegistry) {
        let bytes = Array(text.utf8)
        registry.ingest(bytes[...])
    }

    // MARK: §1 — ANSI-strip golden test

    /// Feed the spike's real `claude` startup bytes through `ingest` with
    /// the dev-channels needle armed; assert the handler fires exactly once
    /// and that the match lands at the dialog's actual offset in the
    /// stripped buffer.
    ///
    /// `raw.bin` is a resumed-spawn capture, so the trust dialog the PRD
    /// originally named is absent — the dev-channels dialog stands in. Its
    /// stripped text carries no inter-word spaces (Claude paints spacing
    /// with CSI cursor moves, which the strip machine removes), hence the
    /// run-together needle.
    func testGoldenAnsiStripFiresOnceAtDialogOffset() throws {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "raw", withExtension: "bin"),
            "raw.bin fixture must be bundled as a test resource"
        )
        let raw = [UInt8](try Data(contentsOf: url))

        let needle = "WARNING:Loadingdevelopmentchannels"
        let registry = ExpectationRegistry()

        var fireCount = 0
        var headAtFire = -1
        // Snapshot the stripped buffer INSIDE the handler — returning
        // `.done` cancels the last matcher, which resets the buffer, so
        // the strip output is only observable mid-handler.
        var strippedAtFire: [UInt8] = []
        registry.register(text: needle) {
            fireCount += 1
            headAtFire = registry.writeHead
            strippedAtFire = registry.strippedView
            return .done
        }

        registry.ingest(raw[...])

        XCTAssertEqual(fireCount, 1, "dev-channels needle appears exactly once in raw.bin")

        // The whole burst is stripped into the buffer before the scan
        // runs, so the write head equals the full stripped length.
        let matchStart = indexOfSubsequence(Array(needle.utf8), in: strippedAtFire)
        XCTAssertNotEqual(matchStart, -1, "needle must be present in the stripped view")
        XCTAssertEqual(matchStart, 246, "dev-channels dialog text lands at stripped offset 246")
        XCTAssertEqual(headAtFire, strippedAtFire.count,
                       "whole burst is stripped before the scan fires the handler")
    }

    // MARK: §2 — Fresh-only scan

    /// Bytes ingested *before* an expectation is registered are invisible
    /// to it — there is no backward scan and no synchronous fire at
    /// register time.
    func testFreshOnlyScanIgnoresPreRegistrationBytes() {
        let registry = ExpectationRegistry()

        // Arm a throwaway matcher so the gate is open and the pre-text is
        // actually written to the buffer (a no-op ingest would prove
        // nothing). It is for a needle that never appears.
        registry.register(text: "ZZZ-never") { .done }
        ingest("the PROMPT marker is here", into: registry)

        var fired = false
        registry.register(text: "PROMPT") {
            fired = true
            return .done
        }

        // A later burst that does NOT contain the needle.
        ingest("subsequent unrelated output", into: registry)
        XCTAssertFalse(fired, "the PROMPT occurrence predates registration — must not fire")
    }

    // MARK: §3 — `.continue` re-arms

    /// A `.continue` handler stays armed; a second burst containing the
    /// same needle fires it again, and the scan resumes past the first
    /// match's end rather than rescanning from the buffer start.
    func testContinueReArmsAndResumesPastMatch() {
        let registry = ExpectationRegistry()

        var fireCount = 0
        registry.register(text: "TICK") {
            fireCount += 1
            return .continue
        }

        ingest("TICK", into: registry)
        XCTAssertEqual(fireCount, 1, "first burst fires once")

        ingest("TICK", into: registry)
        XCTAssertEqual(fireCount, 2, "second burst re-fires the still-armed matcher")

        // A burst with no needle must not refire — proves the scan
        // resumed past the earlier matches and is not rescanning history.
        ingest("no needle here", into: registry)
        XCTAssertEqual(fireCount, 2, "scan resumed past prior matches; no spurious refire")
    }

    /// Two needle occurrences inside a *single* burst fire a `.continue`
    /// matcher twice — the scan loops within one `ingest`.
    func testContinueFiresPerOccurrenceWithinOneBurst() {
        let registry = ExpectationRegistry()
        var fireCount = 0
        registry.register(text: "AB") {
            fireCount += 1
            return .continue
        }
        ingest("AB__AB", into: registry)
        XCTAssertEqual(fireCount, 2, "both occurrences in one burst fire the matcher")
    }

    // MARK: §4 — `.done` removes

    /// A `.done` handler is auto-cancelled; a later burst containing the
    /// same needle does not refire it.
    func testDoneRemovesExpectation() {
        let registry = ExpectationRegistry()

        var fireCount = 0
        registry.register(text: "ONCE") {
            fireCount += 1
            return .done
        }

        ingest("ONCE", into: registry)
        XCTAssertEqual(fireCount, 1)

        ingest("ONCE again", into: registry)
        XCTAssertEqual(fireCount, 1, ".done auto-cancelled the matcher — no refire")
    }

    // MARK: §5 — `cancel(token)` removes

    /// An expectation cancelled via its token never fires, even when a
    /// later burst contains its needle.
    func testCancelByTokenRemovesExpectation() {
        let registry = ExpectationRegistry()

        var fired = false
        let token = registry.register(text: "GHOST") {
            fired = true
            return .done
        }
        registry.cancel(token)

        ingest("here comes GHOST", into: registry)
        XCTAssertFalse(fired, "cancelled matcher must not fire")
    }

    // MARK: §6 — `cancelAll()` removes everything

    /// `cancelAll()` clears every armed expectation; ingesting each of
    /// their needles afterwards fires nothing.
    func testCancelAllRemovesEveryExpectation() {
        let registry = ExpectationRegistry()

        var fires = 0
        registry.register(text: "ALPHA") { fires += 1; return .done }
        registry.register(text: "BETA")  { fires += 1; return .done }
        registry.register(text: "GAMMA") { fires += 1; return .done }

        registry.cancelAll()

        ingest("ALPHA BETA GAMMA", into: registry)
        XCTAssertEqual(fires, 0, "cancelAll removed all three matchers")
    }

    // MARK: §7 — Wraparound straddle

    /// A needle whose bytes straddle the ring's physical wrap point still
    /// matches — the scan splices the post-head and pre-head segments.
    func testWraparoundStraddleMatches() {
        let registry = ExpectationRegistry()
        let capacity = ExpectationRegistry.bufferCapacity
        let needle = "WRAPNEEDLE"

        registry.register(text: needle) { .done }

        var fired = false
        // Re-register so the matcher's registration offset is fresh, then
        // fill the ring to a few bytes short of a full lap so the needle
        // we ingest next lands across the wrap boundary.
        let token = registry.register(text: needle) {
            fired = true
            return .done
        }
        _ = token

        // Filler: enough plain bytes (no ANSI, no needle substring) to
        // leave the write head 4 bytes before the physical end of the ring.
        let fillerLen = capacity - 4
        ingest(String(repeating: "x", count: fillerLen), into: registry)

        // This burst's needle straddles: 4 bytes land at the ring tail,
        // the remainder wraps to the front.
        ingest(needle, into: registry)
        XCTAssertTrue(fired, "needle straddling the ring wrap point must match")
    }

    // MARK: §8 — Gate behaviour

    /// With no expectation armed, `ingest` is a structural no-op: the
    /// write head does not advance. Once a matcher is armed, the next
    /// burst's bytes do show up in the stripped view.
    func testGateNoOpWhenNoExpectationArmed() {
        let registry = ExpectationRegistry()

        // Large burst, nothing armed — must do zero work.
        ingest(String(repeating: "noise ", count: 4096), into: registry)
        XCTAssertEqual(registry.writeHead, 0, "ingest with no matcher armed must not advance the head")
        XCTAssertTrue(registry.strippedView.isEmpty, "no buffer work done while gated")

        // Arm a matcher, then ingest — now the bytes are processed.
        registry.register(text: "WONT-MATCH") { .done }
        ingest("visible payload", into: registry)
        XCTAssertEqual(registry.writeHead, Array("visiblepayload".utf8).count,
                       "post-arm ingest advances the write head by the stripped byte count (spaces dropped)")
        XCTAssertEqual(registry.strippedView, Array("visiblepayload".utf8),
                       "post-arm bytes appear in the post-ANSI-strip view, without spaces")
    }

    /// The buffer is reset (head back to zero, view empty) when the last
    /// expectation is cancelled — the memory-freeing half of the gate.
    func testBufferResetsWhenLastExpectationCancelled() {
        let registry = ExpectationRegistry()
        let token = registry.register(text: "X") { .done }
        ingest("some output", into: registry)
        XCTAssertGreaterThan(registry.writeHead, 0)

        registry.cancel(token)
        XCTAssertEqual(registry.writeHead, 0, "buffer reset when the last matcher is cancelled")
        XCTAssertTrue(registry.strippedView.isEmpty)
    }

    // MARK: Re-entrancy

    /// A handler may `register` a new expectation during its own
    /// invocation; the new matcher captures the current write head and so
    /// only sees output that arrives *after* this point.
    func testHandlerMayRegisterNestedExpectation() {
        let registry = ExpectationRegistry()

        var firstFired = false
        var nestedFired = false

        registry.register(text: "FIRST") {
            firstFired = true
            // Arm the nested matcher mid-handler.
            registry.register(text: "SECOND") {
                nestedFired = true
                return .done
            }
            return .done
        }

        // One burst carries both needles. The nested matcher is armed only
        // when FIRST fires — by then SECOND is already in the buffer behind
        // the registration offset, so fresh-only semantics keep it silent.
        ingest("FIRST then SECOND", into: registry)
        XCTAssertTrue(firstFired)
        XCTAssertFalse(nestedFired, "nested matcher must not see output that predates its registration")

        // A later burst with SECOND does fire the nested matcher.
        ingest("now SECOND arrives", into: registry)
        XCTAssertTrue(nestedFired, "nested matcher fires on post-registration output")
    }

    // MARK: - Helpers

    /// First index at which `needle` occurs as a contiguous subsequence of
    /// `haystack`, or -1. Plain byte search — the registry's own matcher
    /// is the unit under test, so the assertion helper must not reuse it.
    private func indexOfSubsequence(_ needle: [UInt8], in haystack: [UInt8]) -> Int {
        guard !needle.isEmpty, needle.count <= haystack.count else { return -1 }
        let last = haystack.count - needle.count
        var start = 0
        while start <= last {
            var matched = true
            for offset in 0..<needle.count where haystack[start + offset] != needle[offset] {
                matched = false
                break
            }
            if matched { return start }
            start += 1
        }
        return -1
    }

    // MARK: Claude Code 2.1.308

    /// The real startup of Claude Code 2.1.308 through the production
    /// chain: dev-channels dialog, then the TUI-ready footer, which this
    /// version paints with literal spaces ("bypass permissions on"). The
    /// needles were written against cursor-move spacing; spaces are ignored
    /// on both sides, so both renderings match. Before the fix the ready
    /// matcher never fired and a reviewer spawned behind a Node install
    /// waited forever for its brief.
    func testClaude2_1_308StartupReachesReady() throws {
        func fixture(_ name: String) throws -> [UInt8] {
            let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "bin"), "\(name).bin must be bundled")
            return [UInt8](try Data(contentsOf: url))
        }
        let registry = ExpectationRegistry()
        var events: [String] = []
        registry.register(text: ClaudeTerminal.devChannelsDialogNeedle) {
            events.append("dialog")
            registry.register(text: ClaudeTerminal.tuiReadyNeedle) { events.append("ready"); return .done }
            return .done
        }
        registry.ingest(try fixture("claude-2.1.308-dialog")[...])
        XCTAssertEqual(events, ["dialog"])
        registry.ingest(try fixture("claude-2.1.308-ready")[...])
        XCTAssertEqual(events, ["dialog", "ready"])
    }

    func testSpacesAreIgnoredInNeedleAndOutput() {
        let registry = ExpectationRegistry()
        var fired = 0
        registry.register(text: "bypass permissions on") { fired += 1; return .continue }
        registry.ingest(Array("⏵⏵ bypass\u{1b}[1Cpermissions\ton (shift+tab)".utf8)[...])
        registry.ingest(Array("bypasspermissionson".utf8)[...])
        XCTAssertEqual(fired, 2)
    }
}

