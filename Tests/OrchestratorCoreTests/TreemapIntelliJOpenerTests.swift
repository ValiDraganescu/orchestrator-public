import XCTest
@testable import OrchestratorCore

/// The IDEA fallback chain: REST → Toolbox launcher → installed app →
/// unavailable. Every rung is driven through `IntelliJOpener.Environment`, so
/// none of this needs an IDEA installed or a socket open.
final class TreemapIntelliJOpenerTests: XCTestCase {

    // MARK: - Recorder

    /// Thread-safe request log. `findIDEAPort` probes all 20 ports
    /// concurrently, so `get` is called from many tasks at once — an unlocked
    /// array here would be a data race, not just a flaky assertion.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [URLRequest] = []
        private var _launcherCalls: [(String, [String])] = []
        private var _editorCalls: [(String, OpenInEditors.Entry)] = []

        var requests: [URLRequest] { lock.withLock { _requests } }
        var launcherCalls: [(String, [String])] { lock.withLock { _launcherCalls } }
        var editorCalls: [(String, OpenInEditors.Entry)] { lock.withLock { _editorCalls } }

        func record(_ request: URLRequest) { lock.withLock { _requests.append(request) } }
        func recordLauncher(_ path: String, _ args: [String]) {
            lock.withLock { _launcherCalls.append((path, args)) }
        }
        func recordEditor(_ path: String, _ entry: OpenInEditors.Entry) {
            lock.withLock { _editorCalls.append((path, entry)) }
        }

        /// The single `/api/file` request, if one was made.
        var fileRequest: URLRequest? {
            requests.first { $0.url?.path == "/api/file" }
        }
    }

    private func about(_ productName: String) -> Data {
        Data(#"{"productName":"\#(productName)","buildNumber":"IU-243.1"}"#.utf8)
    }

    private let ideaEntry = OpenInEditors.Entry(
        name: "IntelliJ IDEA",
        bundleID: "com.jetbrains.intellij",
        appURL: URL(fileURLWithPath: "/Applications/IntelliJ IDEA.app")
    )

    /// An Environment with every rung switched off; each test opens just the
    /// ones it is about.
    private func environment(
        recorder: Recorder,
        get: @escaping (URLRequest) async -> (Int, Data)?,
        fileExists: @escaping (String) -> Bool = { _ in false },
        runLauncher: @escaping (String, [String]) -> Bool = { _, _ in false },
        installedIDEA: @escaping () -> OpenInEditors.Entry? = { nil },
        isRunning: @escaping (OpenInEditors.Entry) -> Bool = { _ in false }
    ) -> IntelliJOpener.Environment {
        IntelliJOpener.Environment(
            get: { request in
                recorder.record(request)
                return await get(request)
            },
            fileExists: fileExists,
            runLauncher: { path, args in
                recorder.recordLauncher(path, args)
                return runLauncher(path, args)
            },
            installedIDEA: installedIDEA,
            isRunning: isRunning,
            openWithEditor: { path, entry in recorder.recordEditor(path, entry) }
        )
    }

    // MARK: - REST

    /// PyCharm squats on the first port; the IDEA behind it still wins, and
    /// the open call carries the Origin header that suppresses IDEA's
    /// per-request trust dialog.
    func testRESTPicksTheIDEAPortAndSendsTheOriginHeader() async {
        let recorder = Recorder()
        let env = environment(recorder: recorder) { request in
            guard let port = request.url?.port else { return nil }
            switch (port, request.url?.path) {
            case (63342, "/api/about"): return (200, self.about("PyCharm"))
            case (63343, "/api/about"): return (200, self.about("IDEA"))
            case (63343, "/api/file"): return (200, Data())
            default: return nil
            }
        }

        let outcome = await IntelliJOpener.open(absolutePath: "/tmp/x.swift", env: env)

        XCTAssertEqual(outcome, .rest(port: 63343))

        let fileRequest = try? XCTUnwrap(recorder.fileRequest)
        guard let fileRequest, let url = fileRequest.url else {
            return XCTFail("no /api/file request was made")
        }
        XCTAssertEqual(url.host, "127.0.0.1")
        XCTAssertEqual(url.port, 63343)
        XCTAssertEqual(fileRequest.value(forHTTPHeaderField: "Origin"), "http://localhost")

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "file" }?.value, "/tmp/x.swift")
        XCTAssertEqual(items.first { $0.name == "line" }?.value, "1")
        XCTAssertEqual(items.first { $0.name == "column" }?.value, "1")
        XCTAssertEqual(items.first { $0.name == "focused" }?.value, "true")
        // The query is percent-encoded where it must be: "/" is legal
        // unescaped in a query value (RFC 3986), so URLComponents leaves it
        // alone and IDEA reads the path back verbatim. What matters is that
        // the value round-trips — see testFileURLPercentEncodesAwkwardPaths
        // for the space-in-filename case.
        XCTAssertTrue(url.query?.contains("file=/tmp/x.swift") ?? false,
                      "unexpected query encoding: \(url.query ?? "nil")")

        XCTAssertTrue(recorder.launcherCalls.isEmpty, "REST succeeded; launcher must not run")
        XCTAssertTrue(recorder.editorCalls.isEmpty, "REST succeeded; editor must not open")
    }

    /// A path outside every content root (or a 429) is not an open: the chain
    /// must keep walking rather than claim success.
    func testRESTNon200FallsThroughToTheLauncher() async {
        let recorder = Recorder()
        let env = environment(
            recorder: recorder,
            get: { request in
                switch (request.url?.port, request.url?.path) {
                case (63342, "/api/about"): return (200, self.about("IDEA"))
                case (63342, "/api/file"): return (404, Data())
                default: return nil
                }
            },
            fileExists: { _ in true },
            runLauncher: { _, _ in true },
            installedIDEA: { self.ideaEntry },
            isRunning: { _ in true }
        )

        let outcome = await IntelliJOpener.open(
            absolutePath: "/tmp/proj/y.kt", line: 7, projectRoot: "/tmp/proj", env: env)

        XCTAssertEqual(outcome, .launcher)
        XCTAssertEqual(recorder.launcherCalls.count, 1)
        XCTAssertEqual(
            recorder.launcherCalls.first?.0,
            "/Applications/IntelliJ IDEA.app/Contents/MacOS/idea")
        // Project dir first: the launcher rejects `--line` in first position.
        XCTAssertEqual(
            recorder.launcherCalls.first?.1,
            ["/tmp/proj", "--line", "7", "/tmp/proj/y.kt"])
    }

    func testFindIDEAPortReturnsNilWhenNothingAnswers() async {
        let recorder = Recorder()
        let env = environment(recorder: recorder) { _ in nil }
        let port = await IntelliJOpener.findIDEAPort(env: env)
        XCTAssertNil(port)
        // Exactly the documented range, no more.
        XCTAssertEqual(recorder.requests.count, 20)
        let ports = Set(recorder.requests.compactMap { $0.url?.port })
        XCTAssertEqual(ports, Set(63342...63361))
    }

    /// Every probe carries the short per-port timeout, so a cold miss across
    /// the whole range stays well under a second.
    func testProbesCarryTheConfiguredTimeout() async {
        let recorder = Recorder()
        let env = environment(recorder: recorder) { _ in nil }
        _ = await IntelliJOpener.findIDEAPort(env: env)
        XCTAssertFalse(recorder.requests.isEmpty)
        for request in recorder.requests {
            XCTAssertEqual(request.timeoutInterval, env.probeTimeout, accuracy: 0.001)
        }
    }

    // MARK: - Launcher

    func testLauncherIsSkippedWhenTheScriptIsMissing() async {
        let recorder = Recorder()
        let env = environment(
            recorder: recorder,
            get: { _ in nil },
            fileExists: { _ in false },
            runLauncher: { _, _ in true },
            installedIDEA: { self.ideaEntry },
            isRunning: { _ in true }
        )

        let outcome = await IntelliJOpener.open(absolutePath: "/tmp/z.java", env: env)

        XCTAssertEqual(outcome, .editor)
        XCTAssertTrue(recorder.launcherCalls.isEmpty, "missing CLI must not be run")
    }

    /// Run cold, the CLI binary *is* IDEA and would become our child process
    /// — so a stopped IDEA goes straight to the app rung, which launches it.
    func testLauncherIsSkippedWhenIDEAIsNotRunning() async {
        let recorder = Recorder()
        let env = environment(
            recorder: recorder,
            get: { _ in nil },
            fileExists: { _ in true },
            runLauncher: { _, _ in true },
            installedIDEA: { self.ideaEntry },
            isRunning: { _ in false }
        )

        let outcome = await IntelliJOpener.open(absolutePath: "/tmp/z.java", env: env)

        XCTAssertEqual(outcome, .editor)
        XCTAssertTrue(recorder.launcherCalls.isEmpty)
        XCTAssertEqual(recorder.editorCalls.count, 1)
    }

    /// No project root → just the file; IDEA picks the window itself.
    func testCLIArgumentsWithoutAProjectRootCarryOnlyTheFile() {
        XCTAssertEqual(
            IntelliJOpener.cliArguments(projectRoot: nil, absolutePath: "/tmp/a.kt", line: 3),
            ["/tmp/a.kt"])
        XCTAssertEqual(
            IntelliJOpener.cliArguments(projectRoot: "", absolutePath: "/tmp/a.kt", line: 3),
            ["/tmp/a.kt"])
    }

    /// The script exists but fails to spawn — still not an open.
    func testLauncherFailureFallsThroughToTheEditor() async {
        let recorder = Recorder()
        let env = environment(
            recorder: recorder,
            get: { _ in nil },
            fileExists: { _ in true },
            runLauncher: { _, _ in false },
            installedIDEA: { self.ideaEntry },
            isRunning: { _ in true }
        )

        let outcome = await IntelliJOpener.open(absolutePath: "/tmp/z.java", env: env)

        XCTAssertEqual(outcome, .editor)
        XCTAssertEqual(recorder.editorCalls.count, 1)
    }

    // MARK: - Editor and unavailable

    func testInstalledIDEAEntryOpensTheFile() async {
        let recorder = Recorder()
        let env = environment(
            recorder: recorder,
            get: { _ in nil },
            installedIDEA: { self.ideaEntry }
        )

        let outcome = await IntelliJOpener.open(absolutePath: "/tmp/a.swift", env: env)

        XCTAssertEqual(outcome, .editor)
        XCTAssertEqual(recorder.editorCalls.count, 1)
        XCTAssertEqual(recorder.editorCalls.first?.0, "/tmp/a.swift")
        XCTAssertEqual(recorder.editorCalls.first?.1.name, "IntelliJ IDEA")
        XCTAssertEqual(recorder.editorCalls.first?.1.bundleID, "com.jetbrains.intellij")
    }

    /// The end of the chain — what makes the pane show its toast.
    func testNothingAvailableIsUnavailable() async {
        let recorder = Recorder()
        let env = environment(recorder: recorder, get: { _ in nil })

        let outcome = await IntelliJOpener.open(absolutePath: "/tmp/a.swift", env: env)

        XCTAssertEqual(outcome, .unavailable)
        XCTAssertTrue(recorder.editorCalls.isEmpty)
    }

    // MARK: - Defaults

    /// A filename with a space must not corrupt the query.
    func testFileURLPercentEncodesAwkwardPaths() throws {
        let url = try XCTUnwrap(
            IntelliJOpener.fileURL(port: 63342, absolutePath: "/tmp/my file.swift", line: 1))
        let items = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "file" }?.value, "/tmp/my file.swift")
        XCTAssertFalse(url.absoluteString.contains(" "))
    }
}
