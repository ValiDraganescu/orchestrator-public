import XCTest
import SwiftTerm
@testable import OrchestratorCore

/// The app survives writes to a reader that went away, and the processes
/// it starts don't inherit what it set up for itself.
final class ProcessHygieneTests: XCTestCase {
    override func setUp() {
        ProcessHygiene.install()
    }

    /// Unguarded, this write is a SIGPIPE that kills the test runner.
    func testWriteToClosedPipeFailsInsteadOfKilling() {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&ends), 0)
        close(ends[0])
        let byte: UInt8 = 1
        let n = withUnsafePointer(to: byte) { write(ends[1], $0, 1) }
        XCTAssertEqual(n, -1)
        XCTAssertEqual(errno, EPIPE)
        close(ends[1])
    }

    /// A leaked pipe write end kept `Worktrees.runGit` from ever reading EOF.
    func testPtyChildDoesNotInheritAppPipe() throws {
        let pipe = Pipe()
        let leaked = pipe.fileHandleForWriting.fileDescriptor
        let seen = try runInPty("if { true >&\(leaked); } 2>/dev/null; then echo open; else echo closed; fi")
        XCTAssertEqual(seen, "closed", "pipe fd \(leaked) leaked into the shell")
        // The parent's descriptor is untouched.
        XCTAssertEqual(fcntl(leaked, F_GETFD) & FD_CLOEXEC, 0)
    }

    /// With SIGPIPE ignored, `yes` reports "Broken pipe"; with the default
    /// it dies quietly, as in any normal shell.
    func testPtyChildGetsDefaultSigpipe() throws {
        XCTAssertEqual(try runInPty("{ yes | true; } 2>&1"), "")
    }

    /// Runs `script` through SwiftTerm's own `forkpty` path; returns its
    /// stdout (redirected to a file, not the pty).
    private func runInPty(_ script: String) throws -> String {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("hygiene-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: out) }
        var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        let child = try XCTUnwrap(PseudoTerminalHelpers.fork(
            andExec: "/bin/sh", args: ["sh", "-c", "(\(script)) > '\(out)'"], env: [], desiredWindowSize: &size))
        var status: Int32 = 0
        waitpid(child.pid, &status, 0)
        close(child.masterFd)
        return try String(contentsOfFile: out, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
