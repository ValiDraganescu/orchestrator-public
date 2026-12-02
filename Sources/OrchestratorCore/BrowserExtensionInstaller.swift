import Foundation
import OrchestratorShared

/// Manages the Chrome/Firefox native messaging host manifests that point a
/// browser extension at the bundled `orc` binary. The host id
/// `com.orchestrator.assistant` is what the extension sends to
/// `chrome.runtime.connectNative` / `browser.runtime.connectNative`; the OS
/// looks up that name in a per-browser well-known directory and execs the
/// `path` field as a stdio child.
///
/// Mirrors SecondMe's `NativeHostInstaller` (see ValentineOS repo) but writes
/// manifests for `orc`, not the app binary, since `orc` is what speaks the
/// control-socket protocol.
public enum BrowserExtensionInstaller {

    public static let nativeHostName = "com.orchestrator.assistant"

    public static let chromeManifestDir = realHome + "/Library/Application Support/Google/Chrome/NativeMessagingHosts"
    public static let chromeManifestPath = chromeManifestDir + "/\(nativeHostName).json"

    public static let firefoxManifestDir = realHome + "/Library/Application Support/Mozilla/NativeMessagingHosts"
    public static let firefoxManifestPath = firefoxManifestDir + "/\(nativeHostName).json"

    // MARK: - Status

    public struct Status {
        public var chromeInstalled: Bool
        public var chromeExtensionId: String?
        public var firefoxInstalled: Bool
        public var firefoxExtensionId: String?
        public var hostBinaryPath: String?

        public init(
            chromeInstalled: Bool,
            chromeExtensionId: String? = nil,
            firefoxInstalled: Bool,
            firefoxExtensionId: String? = nil,
            hostBinaryPath: String? = nil
        ) {
            self.chromeInstalled = chromeInstalled
            self.chromeExtensionId = chromeExtensionId
            self.firefoxInstalled = firefoxInstalled
            self.firefoxExtensionId = firefoxExtensionId
            self.hostBinaryPath = hostBinaryPath
        }
    }

    public static func checkStatus() -> Status {
        let fm = FileManager.default

        let chromeInstalled = fm.fileExists(atPath: chromeManifestPath)
        var chromeExtensionId: String?
        var hostBinaryPath: String?
        if let data = fm.contents(atPath: chromeManifestPath),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let origins = json["allowed_origins"] as? [String],
               let first = origins.first {
                let id = first
                    .replacingOccurrences(of: "chrome-extension://", with: "")
                    .replacingOccurrences(of: "/", with: "")
                if !id.isEmpty {
                    chromeExtensionId = id
                }
            }
            hostBinaryPath = json["path"] as? String
        }

        let firefoxInstalled = fm.fileExists(atPath: firefoxManifestPath)
        var firefoxExtensionId: String?
        if let data = fm.contents(atPath: firefoxManifestPath),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let extensions = json["allowed_extensions"] as? [String],
               let first = extensions.first, !first.isEmpty {
                firefoxExtensionId = first
            }
            if hostBinaryPath == nil {
                hostBinaryPath = json["path"] as? String
            }
        }

        if hostBinaryPath == nil {
            hostBinaryPath = resolveOrcBinary()
        }

        return Status(
            chromeInstalled: chromeInstalled,
            chromeExtensionId: chromeExtensionId,
            firefoxInstalled: firefoxInstalled,
            firefoxExtensionId: firefoxExtensionId,
            hostBinaryPath: hostBinaryPath
        )
    }

    // MARK: - Install

    public static func installChrome(extensionId: String) throws {
        try refuseInLab()
        let fm = FileManager.default
        guard let orc = resolveOrcBinary() else {
            throw Err("Cannot locate the bundled `orc` binary.")
        }
        try fm.createDirectory(atPath: chromeManifestDir, withIntermediateDirectories: true)

        let manifest = """
        {
          "name": "\(nativeHostName)",
          "description": "Orchestrator Assistant - bridge for Chrome",
          "path": "\(orc)",
          "type": "stdio",
          "allowed_origins": [
            "chrome-extension://\(extensionId)/"
          ]
        }
        """
        try manifest.write(toFile: chromeManifestPath, atomically: true, encoding: .utf8)
    }

    public static func installFirefox(extensionId: String) throws {
        try refuseInLab()
        let fm = FileManager.default
        guard let orc = resolveOrcBinary() else {
            throw Err("Cannot locate the bundled `orc` binary.")
        }
        try fm.createDirectory(atPath: firefoxManifestDir, withIntermediateDirectories: true)

        let manifest = """
        {
          "name": "\(nativeHostName)",
          "description": "Orchestrator Assistant - bridge for Firefox",
          "path": "\(orc)",
          "type": "stdio",
          "allowed_extensions": [
            "\(extensionId)"
          ]
        }
        """
        try manifest.write(toFile: firefoxManifestPath, atomically: true, encoding: .utf8)
    }

    // MARK: - Auto-update manifest path on app launch

    /// Called from `applicationDidFinishLaunching`. Rewrites the `path` field
    /// in any existing manifest to point at the current `orc` binary, so a
    /// move/upgrade of the bundle doesn't break the extension. No-op if the
    /// manifest is missing or already up to date.
    public static func updateManifestIfNeeded() {
        guard !AppFlavor.isLab, let orc = resolveOrcBinary() else { return }
        updateManifestPath(at: chromeManifestPath, hostBinary: orc)
        updateManifestPath(at: firefoxManifestPath, hostBinary: orc)
    }

    private static func updateManifestPath(at path: String, hostBinary: String) {
        guard FileManager.default.fileExists(atPath: path),
              let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let currentPath = json["path"] as? String else { return }

        if currentPath == hostBinary { return }

        var updated = json
        updated["path"] = hostBinary
        guard let updatedData = try? JSONSerialization.data(withJSONObject: updated, options: .prettyPrinted) else { return }
        try? updatedData.write(to: URL(fileURLWithPath: path))
    }

    // MARK: - Helpers

    /// The manifests are machine-wide: one written by the Lab would point
    /// the browser extension at the Lab's `orc` instead of the daily driver.
    private static func refuseInLab() throws {
        if AppFlavor.isLab {
            throw Err("Orchestrator Lab never installs the browser host; install it from Orchestrator.")
        }
    }

    /// Same order as `ProjectInitializer.resolveOrcBinary`: the sibling
    /// `orc` next to the running app binary, then `$ORCHESTRATOR_BIN`.
    /// Returns nil if neither applies — callers surface this as an
    /// install error rather than writing a manifest pointing at a
    /// non-existent path.
    public static func resolveOrcBinary() -> String? {
        ProjectInitializer.resolveOrcBinary(sibling: Shell.orcBinaryPath(), environment: ProcessInfo.processInfo.environment)
    }

    private static var realHome: String {
        // Sandbox-aware home: `NSHomeDirectory()` returns the container path
        // when sandboxed, but Orchestrator runs unsandboxed (see CLAUDE.md
        // "Distribution notes"), so this is just the user's $HOME. Keeping
        // the wrapper to mirror SecondMe's call site and stay sandbox-ready.
        NSHomeDirectory()
    }

    private static func Err(_ msg: String) -> NSError {
        NSError(domain: "com.orchestrator.installer", code: 1,
                userInfo: [NSLocalizedDescriptionKey: msg])
    }
}
