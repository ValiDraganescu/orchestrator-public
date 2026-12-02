import AppKit
import Foundation

/// Open a file in the running IntelliJ IDEA.
///
/// Three ways down, in order, first one that works wins:
///
/// 1. **REST.** IDEA's built-in HTTP server listens on the first free port in
///    `63342...63361`. `GET /api/about` identifies it (`productName == "IDEA"`;
///    other JetBrains IDEs take the neighbouring ports), then
///    `GET /api/file?file=…` opens the path. IDEA runs one process per install
///    serving every project window and routes the path to the window whose
///    content roots contain it — so no project ever needs naming.
/// 2. **The running app's own CLI.** `<IDEA.app>/Contents/MacOS/idea
///    <projectRoot> --line N <file>` hands the file to the running instance
///    and exits. Only while IDEA is running: run cold, that binary *is* IDEA
///    and would live as our child. The project directory comes first
///    because the launcher rejects `--line` as its first argument
///    ("unrecognized option") — which is also why the Toolbox script
///    (`open -na … --args --line N file`) is not used: it flashed a second
///    IDEA in the Dock and opened nothing (2026-09-15, IDEA 2026.2, where
///    `/api/file` answers 404 for every path).
/// 3. **The installed app**, through the shared `OpenInEditors` catalog —
///    launches IDEA when it isn't running; cannot carry the line.
///
/// Nothing available → `.unavailable`, which the caller surfaces as
/// `unavailableMessage`.
///
/// Render-cycle safety (CLAUDE.md): every path here is async or spawns a
/// process, so this must never be called from a view body — the treemap pane
/// calls it inside the click closure's `Task`.
public enum IntelliJOpener {

    /// Which rung of the ladder actually opened the file.
    public enum Outcome: Equatable {
        case rest(port: Int)
        /// The app's bundled CLI took the file.
        case launcher
        case editor
        case unavailable
    }

    /// The message shown when no IDEA could be reached at all.
    public static let unavailableMessage = "IntelliJ IDEA is not running"

    /// Sent on every REST call. Without it IDEA pops a trust dialog *per
    /// request* — the origin makes it treat us as a local caller.
    static let originHeader = "http://localhost"

    // MARK: - Environment

    /// Injectable seams, so the whole fallback chain is unit-testable with no
    /// IDEA installed and no network. `.live` wires the real implementations.
    public struct Environment {

        /// IDEA's built-in server port scan range.
        public var portRange: ClosedRange<Int> = 63342...63361

        /// Per-probe timeout. Twenty ports are probed concurrently, so a total
        /// miss costs roughly this long, not 20× it.
        public var probeTimeout: TimeInterval = 0.4

        /// Perform a GET. Returns status + body, or nil when the connection
        /// itself failed (nothing listening on that port — the common case).
        public var get: (URLRequest) async -> (Int, Data)?

        public var fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }

        /// Fire-and-forget the app's CLI. Returns whether it started; never
        /// waits for exit.
        public var runLauncher: (String, [String]) -> Bool

        /// The installed IntelliJ IDEA (or CE) entry, if any.
        public var installedIDEA: () -> OpenInEditors.Entry?

        /// Is that app running right now? Gates the CLI rung.
        public var isRunning: (OpenInEditors.Entry) -> Bool

        public var openWithEditor: (String, OpenInEditors.Entry) -> Void

        public init(
            portRange: ClosedRange<Int> = 63342...63361,
            probeTimeout: TimeInterval = 0.4,
            get: @escaping (URLRequest) async -> (Int, Data)?,
            fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
            runLauncher: @escaping (String, [String]) -> Bool,
            installedIDEA: @escaping () -> OpenInEditors.Entry?,
            isRunning: @escaping (OpenInEditors.Entry) -> Bool = { entry in
                !NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleID).isEmpty
            },
            openWithEditor: @escaping (String, OpenInEditors.Entry) -> Void
        ) {
            self.portRange = portRange
            self.probeTimeout = probeTimeout
            self.get = get
            self.fileExists = fileExists
            self.runLauncher = runLauncher
            self.installedIDEA = installedIDEA
            self.isRunning = isRunning
            self.openWithEditor = openWithEditor
        }

        public static let live = Environment(
            get: { request in
                do {
                    let (data, response) = try await URLSession.shared.data(for: request)
                    guard let http = response as? HTTPURLResponse else { return nil }
                    return (http.statusCode, data)
                } catch {
                    // Connection refused / timed out: nothing on this port.
                    return nil
                }
            },
            runLauncher: { path, arguments in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                do {
                    try process.run()
                    return true
                } catch {
                    return false
                }
            },
            installedIDEA: {
                OpenInEditors.installed().first {
                    $0.bundleID == "com.jetbrains.intellij" || $0.bundleID == "com.jetbrains.intellij.ce"
                }
            },
            openWithEditor: { path, entry in
                OpenInEditors.open(path: path, with: entry)
            }
        )
    }

    // MARK: - Port discovery

    /// The lowest port in range answering `/api/about` as IntelliJ IDEA.
    ///
    /// All ports are probed concurrently — a cold miss on 20 ports otherwise
    /// costs 20 × `probeTimeout`. The lowest matching port is chosen, so the
    /// result does not depend on which probe finishes first.
    public static func findIDEAPort(env: Environment = .live) async -> Int? {
        await withTaskGroup(of: Int?.self) { group in
            for port in env.portRange {
                group.addTask { await isIDEA(port: port, env: env) ? port : nil }
            }
            var best: Int?
            for await found in group {
                if let found, found < (best ?? Int.max) { best = found }
            }
            return best
        }
    }

    private static func isIDEA(port: Int, env: Environment) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/about") else { return false }
        guard let (status, body) = await env.get(request(url: url, timeout: env.probeTimeout)),
              status == 200
        else { return false }
        // Every JetBrains IDE answers here; only IDEA's productName is "IDEA".
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let product = json["productName"] as? String
        else { return false }
        return product == "IDEA"
    }

    // MARK: - Open

    /// The app's bundled command-line launcher.
    static func cliPath(for entry: OpenInEditors.Entry) -> String {
        entry.appURL.appendingPathComponent("Contents/MacOS/idea").path
    }

    /// Arguments for the CLI: the project directory first (the launcher
    /// rejects `--line` in first position), then the line, then the file.
    /// Without a project root only the file goes — IDEA picks the window.
    static func cliArguments(projectRoot: String?, absolutePath: String, line: Int) -> [String] {
        guard let projectRoot, !projectRoot.isEmpty else { return [absolutePath] }
        return [projectRoot, "--line", "\(line)", absolutePath]
    }

    /// Open `absolutePath` at `line`, walking the fallback chain.
    /// `projectRoot` is the checkout the file belongs to; it tells IDEA which
    /// window should take the file.
    public static func open(
        absolutePath: String,
        line: Int = 1,
        projectRoot: String? = nil,
        env: Environment = .live
    ) async -> Outcome {
        // 1. REST — a 200 ends the chain. Any other status (404 missing, 403
        //    outside the content roots, 429 rate-limited) means this IDEA
        //    won't take the file, so we keep falling through.
        if let port = await findIDEAPort(env: env),
           let url = fileURL(port: port, absolutePath: absolutePath, line: line),
           let (status, _) = await env.get(request(url: url, timeout: env.probeTimeout)),
           status == 200 {
            return .rest(port: port)
        }

        let entry = env.installedIDEA()

        // 2. The running app's CLI — hands off to the live instance and exits.
        if let entry, env.isRunning(entry) {
            let cli = cliPath(for: entry)
            if env.fileExists(cli),
               env.runLauncher(cli, cliArguments(
                   projectRoot: projectRoot, absolutePath: absolutePath, line: line)) {
                return .launcher
            }
        }

        // 3. The installed app. Launches it if needed; cannot carry the line.
        if let entry {
            env.openWithEditor(absolutePath, entry)
            return .editor
        }

        return .unavailable
    }

    // MARK: - Request building

    /// `/api/file` for one path. `URLComponents` percent-encodes the path, so
    /// spaces and `+` in a filename survive the round trip.
    static func fileURL(port: Int, absolutePath: String, line: Int) -> URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = port
        components.path = "/api/file"
        components.queryItems = [
            URLQueryItem(name: "file", value: absolutePath),
            URLQueryItem(name: "line", value: "\(line)"),
            URLQueryItem(name: "column", value: "1"),
            URLQueryItem(name: "focused", value: "true"),
        ]
        return components.url
    }

    private static func request(url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue(originHeader, forHTTPHeaderField: "Origin")
        return request
    }
}
