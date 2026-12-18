import Foundation

/// Outcome a matcher handler returns to the registry.
///
/// - `.done`: the registry auto-cancels the expectation — it will never
///   fire again.
/// - `.continue`: the expectation stays armed; the next scan resumes
///   immediately after the matched substring's end, so output between
///   the match and the handler's return is never skipped.
public enum ExpectationResult {
    case done
    case `continue`
}

/// Opaque, value-typed handle returned by `ExpectationRegistry.register`.
///
/// There is no public initializer — callers can only obtain a token from
/// `register` and hand it back to `cancel`. Tokens are monotonically
/// numbered so a stale token (whose expectation already fired or was
/// cancelled) is simply not found and `cancel` is a harmless no-op.
public struct ExpectationToken: Hashable {
    fileprivate let id: UInt64
    fileprivate init(id: UInt64) { self.id = id }
}

/// Pure substring-matcher over a rolling, ANSI-stripped view of PTY output.
/// Spaces and tabs are not part of the view, nor of a needle: "bypass
/// permissions on" and `bypasspermissionson` are the same needle, whether
/// the TUI paints the gaps as spaces or as cursor moves.
///
/// `ExpectationRegistry` takes raw byte slices in via `ingest`, strips ANSI
/// escape sequences with a hand-rolled state machine, appends the result to
/// a 1 MB wraparound buffer, and fires the handler of any armed expectation
/// whose needle first appears in the post-registration output.
///
/// It has **no AppKit / SwiftTerm / Dispatch dependency** — bytes in,
/// handler-fire events out — so it is fully unit-testable without a PTY.
/// Marshalling handler invocation onto a queue is the caller's job.
///
/// ## Contracts
/// - **Gate.** When no expectation is armed, `ingest` is a structural
///   no-op: no strip, no buffer write, no scan. The buffer starts empty
///   when the first expectation arms and is reset when the last cancels.
/// - **Fresh-only.** An expectation only sees bytes that arrive *after*
///   its `register` call; there is no backward scan and no synchronous
///   fire at registration time.
/// - **Wraparound.** A needle that straddles the buffer's wrap point still
///   matches — the scan splices the post-head and pre-head segments.
/// - **Re-entrancy.** A handler may call `register` during its own
///   invocation; the new expectation captures the current write head and
///   so naturally never matches output it has already seen.
public final class ExpectationRegistry {
    /// Capacity of the rolling ANSI-stripped buffer. 1 MiB — large enough
    /// that any realistic startup-dialog needle stays resident between the
    /// burst that paints it and the burst that the matcher scans.
    public static let bufferCapacity = 1 << 20

    /// One armed matcher: its needle, its handler, and the absolute byte
    /// count at which it was registered (`registeredAt`) / the absolute
    /// byte count up to which it has already been scanned (`scannedUpTo`).
    ///
    /// Offsets are *absolute* — total bytes ever written to the buffer,
    /// not buffer indices — so they survive wraparound. The buffer only
    /// retains the last `bufferCapacity` bytes; an offset older than
    /// `totalWritten - bufferCapacity` has scrolled out and is clamped on
    /// read.
    private final class Expectation {
        let token: ExpectationToken
        let needle: [UInt8]
        let handler: () -> ExpectationResult
        /// Absolute write-head position captured at `register` time.
        let registeredAt: Int
        /// Absolute offset of the next unscanned byte. Advances past a
        /// match end on `.continue` so the same occurrence never refires.
        var scannedUpTo: Int

        init(token: ExpectationToken, needle: [UInt8], registeredAt: Int,
             handler: @escaping () -> ExpectationResult) {
            self.token = token
            self.needle = needle
            self.handler = handler
            self.registeredAt = registeredAt
            self.scannedUpTo = registeredAt
        }
    }

    // MARK: Buffer state

    /// Fixed-size ring. Allocated lazily on first arm, freed on `cancelAll`.
    private var buffer: [UInt8] = []
    /// Index in `buffer` where the next stripped byte will be written.
    private var head = 0
    /// Total bytes ever written to the ring across its whole lifetime.
    /// Absolute offsets are measured against this.
    private var totalWritten = 0

    // MARK: Expectation state

    private var expectations: [Expectation] = []
    private var nextTokenID: UInt64 = 0

    // MARK: ANSI strip state machine

    private enum StripState {
        case normal       // passing printable bytes through
        case esc          // saw 0x1b, deciding what kind of sequence
        case csi          // inside ESC[ … consuming until a final byte
        case osc          // inside ESC] … consuming until BEL or ST
        case oscEsc       // inside OSC, saw 0x1b — expecting '\' to close (ST)
        case charset      // saw ESC( or ESC) — consuming exactly one byte
    }
    /// Strip state persists across `ingest` calls so an escape sequence
    /// split across two PTY bursts is still stripped correctly.
    private var stripState: StripState = .normal

    public init() {}

    // MARK: - Public surface

    /// Arm a new expectation. Captures the buffer's current write head as
    /// the expectation's registration offset (fresh-only semantics) and
    /// returns an opaque token for later `cancel`.
    @discardableResult
    public func register(text: String,
                         then handler: @escaping () -> ExpectationResult) -> ExpectationToken {
        let wasEmpty = expectations.isEmpty
        let token = ExpectationToken(id: nextTokenID)
        nextTokenID += 1
        let exp = Expectation(token: token,
                              needle: Array(text.utf8).filter { $0 != 0x20 && $0 != 0x09 },
                              registeredAt: totalWritten,
                              handler: handler)
        expectations.append(exp)
        // First arm on an empty list: allocate the ring from empty. Fresh-only
        // semantics mean there is nothing to backfill.
        if wasEmpty { allocateBuffer() }
        return token
    }

    /// Remove the expectation identified by `token` if it is still armed.
    /// A stale token (already fired `.done`, or already cancelled) is a
    /// harmless no-op. Resets the buffer when the last expectation goes.
    public func cancel(_ token: ExpectationToken) {
        guard let idx = expectations.firstIndex(where: { $0.token == token }) else { return }
        expectations.remove(at: idx)
        if expectations.isEmpty { resetBuffer() }
    }

    /// Remove every armed expectation and reset the buffer to free memory.
    public func cancelAll() {
        expectations.removeAll()
        resetBuffer()
    }

    /// Feed a raw PTY byte slice through the ANSI strip state machine into
    /// the rolling buffer, then scan every armed expectation against the
    /// post-registration output.
    ///
    /// Structural no-op when no expectation is armed — the gate that keeps
    /// idle sessions from paying any ANSI-strip cost.
    public func ingest(_ slice: ArraySlice<UInt8>) {
        guard !expectations.isEmpty else { return }   // GATE
        strip(slice)
        scan()
    }

    // MARK: - Test observability

    /// Total bytes ever written to the rolling buffer — i.e. the absolute
    /// write head. `internal` (not `public`): the production API is
    /// bytes-in / handler-out, but the gate and golden tests need to
    /// observe that no work happened (head unchanged) or where a needle
    /// landed (head value). Exposed via `@testable import` only.
    var writeHead: Int { totalWritten }

    /// The post-ANSI-strip bytes currently resident in the ring, spliced
    /// into oldest-first logical order. Empty when the buffer is not
    /// allocated. `internal` — test observability only (see `writeHead`).
    var strippedView: [UInt8] {
        guard !buffer.isEmpty else { return [] }
        let resident = min(totalWritten, buffer.count)
        guard resident > 0 else { return [] }
        let oldest = oldestPhysicalIndex(resident: resident)
        var out = [UInt8]()
        out.reserveCapacity(resident)
        for offset in 0..<resident {
            out.append(buffer[(oldest + offset) % buffer.count])
        }
        return out
    }

    /// Physical ring index of the oldest resident byte. Pre-wrap the ring
    /// fills from index 0; post-wrap the oldest byte sits at the write
    /// head (where the next write will overwrite it). This single formula
    /// covers both: `(head - resident + capacity) % capacity`.
    private func oldestPhysicalIndex(resident: Int) -> Int {
        let capacity = buffer.count
        return ((head - resident) % capacity + capacity) % capacity
    }

    // MARK: - Buffer lifecycle

    private func allocateBuffer() {
        buffer = [UInt8](repeating: 0, count: Self.bufferCapacity)
        head = 0
        totalWritten = 0
        stripState = .normal
    }

    private func resetBuffer() {
        buffer = []
        head = 0
        totalWritten = 0
        stripState = .normal
    }

    // MARK: - ANSI strip

    /// Append one stripped byte to the ring, advancing the wraparound head
    /// and the absolute write count.
    private func emit(_ byte: UInt8) {
        buffer[head] = byte
        head += 1
        if head == buffer.count { head = 0 }
        totalWritten += 1
    }

    /// Drive the four-state (+ two helper-state) ANSI strip machine over
    /// `slice`, emitting only the printable bytes into the ring.
    ///
    /// Sequences recognised — matching the spike's `strip.py` reference:
    /// - **CSI** `\x1b[ … <final 0x40–0x7e>`
    /// - **OSC** `\x1b] … (\x07 | \x1b\\)`
    /// - **charset select** `\x1b( X` / `\x1b) X`
    /// - **solo escape** `\x1b7` `\x1b8` `\x1b=` `\x1b>`
    private func strip(_ slice: ArraySlice<UInt8>) {
        for byte in slice {
            switch stripState {
            case .normal:
                if byte == 0x1b {
                    stripState = .esc
                } else if byte != 0x20 && byte != 0x09 && byte != 0x0a && byte != 0x0d {
                    // Spaces and tabs are dropped like cursor moves: a TUI
                    // may space words either way (Claude Code 2.1.308
                    // switched its footer from cursor-forward to literal
                    // spaces), and needles are compared without them.
                    // Line breaks too: a narrow terminal wraps a needle's
                    // words onto two lines (the Video tab's agent at 250pt
                    // sat on the dev-channels dialog, 2026-12-18).
                    emit(byte)
                }

            case .esc:
                switch byte {
                case 0x5b:               // '['  → CSI
                    stripState = .csi
                case 0x5d:               // ']'  → OSC
                    stripState = .osc
                case 0x28, 0x29:         // '(' ')' → charset select
                    stripState = .charset
                case 0x37, 0x38, 0x3d, 0x3e:  // '7' '8' '=' '>' → solo escape
                    stripState = .normal
                default:
                    // Unrecognised escape — consume the ESC and this byte,
                    // resume NORMAL. Defensive: the spike showed only the
                    // forms above, but a stray ESC must not wedge the
                    // machine or leak the following byte.
                    stripState = .normal
                }

            case .csi:
                // Final byte of a CSI sequence is in 0x40–0x7e ('@'–'~').
                if (0x40...0x7e).contains(byte) {
                    stripState = .normal
                }
                // else: parameter / intermediate byte — keep consuming.

            case .osc:
                if byte == 0x07 {            // BEL terminates OSC
                    stripState = .normal
                } else if byte == 0x1b {     // possible ST (ESC '\')
                    stripState = .oscEsc
                }
                // else: keep consuming OSC payload.

            case .oscEsc:
                // ESC inside OSC: '\' completes ST and ends the sequence;
                // anything else means the ESC was payload — stay in OSC.
                stripState = (byte == 0x5c) ? .normal : .osc

            case .charset:
                // Charset selects consume exactly one byte after ESC( / ESC).
                stripState = .normal
            }
        }
    }

    // MARK: - Scan

    /// Scan every armed expectation against bytes written since it was last
    /// scanned. Handlers may mutate `expectations` (re-entrant `register`)
    /// and may remove themselves (`.done`), so iterate over a snapshot and
    /// re-resolve membership before applying each result.
    private func scan() {
        var index = 0
        while index < expectations.count {
            let exp = expectations[index]
            index += 1

            // A needle longer than the buffer can never match.
            guard !exp.needle.isEmpty, exp.needle.count <= buffer.count else { continue }

            var keep = true
            // Loop so a single `ingest` that paints the needle twice (or a
            // `.continue` matcher) fires for each occurrence in this burst.
            while true {
                guard let matchEnd = firstMatchEnd(of: exp.needle, after: exp.scannedUpTo) else {
                    // No occurrence starts before the last `needle.count - 1`
                    // bytes, so the next scan can begin there (a match may
                    // still straddle into the next burst). Without this a
                    // matcher that never fires — the trust needle on an
                    // already-trusted cwd — rescanned the whole 1 MiB ring
                    // on every PTY burst for the life of the terminal.
                    exp.scannedUpTo = max(exp.scannedUpTo, totalWritten - exp.needle.count + 1)
                    break
                }
                let result = exp.handler()
                if case .done = result {
                    keep = false
                    break
                }
                // `.continue`: resume immediately past this match's end.
                exp.scannedUpTo = matchEnd
            }

            if !keep, let i = expectations.firstIndex(where: { $0.token == exp.token }) {
                expectations.remove(at: i)
                if i < index { index -= 1 }   // keep the cursor aligned
            }
        }
        if expectations.isEmpty { resetBuffer() }
    }

    /// Find the first occurrence of `needle` that *starts at or after* the
    /// absolute offset `lowerBound`, and return the absolute offset of the
    /// byte just past the match — or `nil` if there is no such occurrence
    /// in the bytes currently resident in the ring.
    ///
    /// The search runs over a logical, wrap-spliced view of the buffer:
    /// the oldest resident byte first, the newest last.
    private func firstMatchEnd(of needle: [UInt8], after lowerBound: Int) -> Int? {
        // Bytes resident in the ring: the last `min(totalWritten, capacity)`.
        let resident = min(totalWritten, buffer.count)
        guard resident >= needle.count else { return nil }
        // Absolute offset of the oldest resident byte.
        let oldestAbs = totalWritten - resident

        // A match may start anywhere in [searchStartAbs, lastStartAbs].
        // `searchStartAbs` is clamped up to the oldest resident byte: a
        // needle that started before that has scrolled out of the ring.
        let searchStartAbs = max(lowerBound, oldestAbs)
        let lastStartAbs = totalWritten - needle.count
        guard searchStartAbs <= lastStartAbs else { return nil }

        let oldestPhysical = oldestPhysicalIndex(resident: resident)
        var startAbs = searchStartAbs
        while startAbs <= lastStartAbs {
            if matches(needle, atAbsoluteOffset: startAbs,
                       oldestAbs: oldestAbs, oldestPhysical: oldestPhysical) {
                return startAbs + needle.count
            }
            startAbs += 1
        }
        return nil
    }

    /// Compare `needle` byte-for-byte against the ring starting at absolute
    /// offset `startAbs`. Reads wrap around the ring's physical end, so a
    /// needle straddling the wrap point compares correctly.
    private func matches(_ needle: [UInt8], atAbsoluteOffset startAbs: Int,
                         oldestAbs: Int, oldestPhysical: Int) -> Bool {
        let capacity = buffer.count
        // Physical ring index of the byte at `startAbs`: walk forward from
        // the oldest resident byte's physical slot, wrapping at the end.
        var physical = (oldestPhysical + (startAbs - oldestAbs)) % capacity
        for needleByte in needle {
            if buffer[physical] != needleByte { return false }
            physical += 1
            if physical == capacity { physical = 0 }
        }
        return true
    }
}
