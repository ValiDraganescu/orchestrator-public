import Darwin
import Foundation
import XCTest

/// Black-box test for the `orc` browser-native-messaging-host wire format.
///
/// We spawn the same `orc` binary the OS execs from a manifest, hand it a
/// trigger argument that looks like a Firefox extension id, write a
/// length-prefixed JSON message to its stdin, and assert the framed
/// response on stdout. The `--native-host-test-echo` flag bypasses the
/// control-socket round-trip so this test does not require the running
/// GUI app.
final class NativeHostWireFormatTests: XCTestCase {

    func testRoundTripsFramedJSONViaTestEcho() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try locateOrcBinary())
        process.arguments = ["--native-host-test-echo"]
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        defer {
            process.terminate()
            process.waitUntilExit()
        }

        // Frame: 4-byte LE length + JSON body.
        let payload = try XCTUnwrap(#"{"event":"password_search","query":"example.com"}"#.data(using: .utf8))
        var lengthLE = UInt32(payload.count).littleEndian
        let prefix = withUnsafeBytes(of: &lengthLE) { Data($0) }
        stdin.fileHandleForWriting.write(prefix)
        stdin.fileHandleForWriting.write(payload)

        // Read response prefix + body. Reading exactly N bytes from a
        // pipe requires looping until satisfied, since `read(maxLength:)`
        // can return short.
        let respPrefix = try readExact(from: stdout.fileHandleForReading, count: 4, timeoutSeconds: 5)
        let respLen: UInt32 = respPrefix.withUnsafeBytes { raw in
            let b0 = UInt32(raw.load(fromByteOffset: 0, as: UInt8.self))
            let b1 = UInt32(raw.load(fromByteOffset: 1, as: UInt8.self))
            let b2 = UInt32(raw.load(fromByteOffset: 2, as: UInt8.self))
            let b3 = UInt32(raw.load(fromByteOffset: 3, as: UInt8.self))
            return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        }
        XCTAssertGreaterThan(respLen, 0)
        XCTAssertLessThan(respLen, 1_048_576)

        let respBody = try readExact(from: stdout.fileHandleForReading, count: Int(respLen), timeoutSeconds: 5)
        let parsed = try JSONSerialization.jsonObject(with: respBody)
        let json = parsed as? [String: Any]
        let result = json?["result"] as? [String: Any]
        let echo = result?["echo"] as? String
        XCTAssertEqual(echo, String(data: payload, encoding: .utf8))
    }

    func testHostExitsCleanlyOnEOF() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try locateOrcBinary())
        process.arguments = ["--native-host-test-echo"]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = Pipe()

        try process.run()
        // Close stdin → EOF → host should drop out of its read loop and exit 0.
        try stdin.fileHandleForWriting.close()

        // Wait for clean exit, with a guard rail so we don't hang the suite.
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            XCTFail("orc native-host did not exit on EOF within 5s")
            return
        }
        XCTAssertEqual(process.terminationStatus, 0, "expected clean exit on EOF")
    }

    // MARK: - Helpers

    /// Locate the `orc` binary the SwiftPM build step produced. `swift test`
    /// builds dependent executables into the same .build/<config> dir as
    /// the test bundle, so we walk up from the running test bundle URL.
    private func locateOrcBinary() throws -> String {
        let bundleURL = Bundle(for: type(of: self)).bundleURL
        // Test bundle is e.g. .build/arm64-apple-macosx/debug/NativeHostTests.xctest
        // and `orc` is its sibling in the same `<config>` dir.
        let configDir = bundleURL.deletingLastPathComponent()
        let candidate = configDir.appendingPathComponent("orc")
        if FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate.path
        }
        // Fallback: SwiftPM sometimes places .xctest one level deeper.
        let parent = configDir.deletingLastPathComponent()
        let alt = parent.appendingPathComponent("orc")
        if FileManager.default.isExecutableFile(atPath: alt.path) {
            return alt.path
        }
        throw NSError(domain: "NativeHostTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "could not locate orc binary near \(bundleURL.path)"
        ])
    }

    private func readExact(from handle: FileHandle, count: Int, timeoutSeconds: TimeInterval) throws -> Data {
        // Use the underlying fd with non-blocking poll so we can honour
        // the timeout. `availableData` blocks on Foundation's pipe layer
        // and can never return short, which makes a stuck child hang the
        // suite forever. POSIX `read` lets us short-read whatever the
        // kernel has buffered; we loop until we hit `count` or the
        // deadline.
        let fd = handle.fileDescriptor
        var buffer = Data()
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var tmp = [UInt8](repeating: 0, count: max(count, 64))
        while buffer.count < count {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw NSError(domain: "NativeHostTests", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "timed out waiting for \(count - buffer.count) more bytes"
                ])
            }
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let timeoutMs = Int32(min(remaining * 1000.0, 1000.0))
            let rc = poll(&pollFD, 1, timeoutMs)
            if rc <= 0 { continue }
            let want = count - buffer.count
            let n = tmp.withUnsafeMutableBufferPointer { ptr -> Int in
                Darwin.read(fd, ptr.baseAddress, want)
            }
            if n == 0 { // EOF
                throw NSError(domain: "NativeHostTests", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "EOF after \(buffer.count) of \(count) bytes"
                ])
            }
            if n < 0 {
                let err = String(cString: strerror(errno))
                throw NSError(domain: "NativeHostTests", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "read error: \(err)"
                ])
            }
            buffer.append(Data(bytes: tmp, count: n))
        }
        return buffer.prefix(count)
    }
}
