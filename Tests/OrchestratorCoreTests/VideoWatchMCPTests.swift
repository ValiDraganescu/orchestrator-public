import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import OrchestratorShared
@testable import OrchestratorCore

/// Black-box: the real `orc mcp` binary, spawned the way Claude Code spawns
/// it, relaying `get_video_frames` / `get_video_transcript` to a real
/// ControlServer socket and answering with MCP image content. The analysis is
/// seeded (no crv run) — `VideoWatchTests.testLivePipeline` covers crv.
@MainActor
final class VideoWatchMCPTests: XCTestCase {
    private var projectDir: URL!
    private var store: TerminalStore!
    private var server: ControlServer!
    private var root: RootProject!
    private var analysisDir: String?

    override func setUp() async throws {
        try await super.setUp()
        TestNamespaceIsolation.activate()
        projectDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orc-vw-mcp-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        store = TerminalStore()
        server = ControlServer(store: store, subagentStore: SubagentStore(),
                               runConfigStore: RunConfigStore(), broker: Broker())
        root = RootProject(id: UUID(), cwd: projectDir.path)
        store.roots.append(root)
        server.start()
    }

    override func tearDown() async throws {
        if let root { unlink(root.controlSocketPath) }
        if let analysisDir { try? FileManager.default.removeItem(atPath: analysisDir) }
        if let projectDir { try? FileManager.default.removeItem(at: projectDir) }
        server = nil; store = nil; root = nil
        try await super.tearDown()
    }

    func testFramesComeBackAsLabelledImages() async throws {
        let source = "https://example.com/\(UUID().uuidString)"
        let id = try seedAnalysis(source: source)
        let mcp = try MCPProcess(orc: try locateOrc(), socket: root.controlSocketPath)
        defer { mcp.stop() }

        let frames = try await mcp.callTool("get_video_frames", ["analysis_id": id, "start_index": 2, "count": 2])
        let content = try XCTUnwrap(frames["content"] as? [[String: Any]])
        XCTAssertEqual(content.compactMap { $0["type"] as? String }, ["text", "text", "image", "text", "image"])
        XCTAssertEqual(content[1]["text"] as? String, "frame 2/3 — frame_002.jpg @ 00:00:01.500 (global)")
        let image = content[2]
        XCTAssertEqual(image["mimeType"] as? String, "image/jpeg")
        let data = try XCTUnwrap(Data(base64Encoded: image["data"] as? String ?? ""))
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(decoded, 0, nil) as? [CFString: Any]
        XCTAssertEqual(props?[kCGImagePropertyPixelWidth] as? Int, 64)

        let bySource = try await mcp.callTool("get_video_transcript", ["source": source])
        let text = (bySource["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        XCTAssertTrue(text.contains("BEGIN UNTRUSTED TRANSCRIPT"), text)
        XCTAssertTrue(text.contains("hello from the video"), text)

        let missing = try await mcp.callTool("get_video_frames", ["analysis_id": "ffffffffffffffff"])
        XCTAssertEqual(missing["isError"] as? Bool, true)
    }

    // MARK: - Helpers

    private func seedAnalysis(source: String) throws -> String {
        let request = try VideoWatchRequest(args: ["source": AnyCodable(source)])
        let key = request.cacheKey
        let dir = ((VideoWatcher.shared.root as NSString).appendingPathComponent("analyses") as NSString)
            .appendingPathComponent(key)
        analysisDir = dir
        let out = (dir as NSString).appendingPathComponent("out")
        let framesDir = (out as NSString).appendingPathComponent("frames")
        try FileManager.default.createDirectory(atPath: framesDir, withIntermediateDirectories: true)
        var rows: [[String: Any]] = []
        for i in 1...3 {
            let name = String(format: "frame_%03d.jpg", i)
            try writeJPEG(to: (framesDir as NSString).appendingPathComponent(name), shade: CGFloat(i) / 3)
            rows.append(["file": name, "timestamp_sec": Double(i - 1) * 1.5,
                         "timestamp": String(format: "00:00:%06.3f", Double(i - 1) * 1.5), "selection_reason": "global"])
        }
        try JSONSerialization.data(withJSONObject: ["frames": rows])
            .write(to: URL(fileURLWithPath: (out as NSString).appendingPathComponent("frames.json")))
        try "source: \(source)".write(toFile: (out as NSString).appendingPathComponent("MANIFEST.txt"), atomically: true, encoding: .utf8)
        try "hello from the video".write(toFile: (out as NSString).appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try JSONSerialization.data(withJSONObject: ["source": source])
            .write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("request.json")))
        FileManager.default.createFile(atPath: (dir as NSString).appendingPathComponent("done"), contents: Data())
        return key
    }

    private func writeJPEG(to path: String, shade: CGFloat) throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: shade, green: 0.2, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        let image = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                                  UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func locateOrc() throws -> String {
        let configDir = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
        for dir in [configDir, configDir.deletingLastPathComponent()] {
            let candidate = dir.appendingPathComponent("orc").path
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        throw XCTSkip("orc binary not built next to the test bundle")
    }
}

/// `orc mcp` over stdio: newline-delimited JSON-RPC, initialize handshake
/// first. Reads happen on a background thread so the ControlServer (main
/// actor) keeps serving the relayed requests.
private final class MCPProcess: @unchecked Sendable {
    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private var nextID = 1

    init(orc: String, socket: String) throws {
        process.executableURL = URL(fileURLWithPath: orc)
        process.arguments = ["mcp"]
        var env = ProcessInfo.processInfo.environment
        env["ORCHESTRATOR_SOCKET"] = socket
        env["ORCHESTRATOR_SESSION_ID"] = UUID().uuidString
        process.environment = env
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    func stop() {
        try? stdin.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    func callTool(_ name: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        if nextID == 1 {
            _ = try await rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                             "clientInfo": ["name": "test", "version": "1"]])
            try write(["jsonrpc": "2.0", "method": "notifications/initialized"])
        }
        return try await rpc("tools/call", ["name": name, "arguments": arguments])
    }

    private func write(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        stdin.fileHandleForWriting.write(data)
    }

    private func rpc(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let id = nextID
        nextID += 1
        try write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let reader = stdout.fileHandleForReading
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                var buffer = Data()
                let deadline = Date().addingTimeInterval(15)
                while Date() < deadline {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let nl = buffer.firstIndex(of: 0x0A) {
                        let line = buffer.subdata(in: buffer.startIndex..<nl)
                        buffer.removeSubrange(buffer.startIndex...nl)
                        if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                           obj["id"] as? Int == id {
                            cont.resume(returning: obj["result"] as? [String: Any] ?? obj)
                            return
                        }
                    }
                }
                cont.resume(throwing: NSError(domain: "MCPProcess", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "no response to \(method)"]))
            }
        }
    }
}
