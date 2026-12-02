import Foundation
import OrchestratorShared

/// Redirect every Orchestrator persistence root (state.json, sockets, logs,
/// vault) away from the live `~/Library/Application Support/Orchestrator/`
/// tree for the duration of the test process.
///
/// Why this exists: `swift test` runs under the `xctest` harness, whose
/// `Bundle.main` is NOT an Orchestrator bundle — so `OrchestratorTest.app`'s
/// `CFBundleName` trick (which isolates the *GUI* test bundle) does nothing
/// for unit tests. Any test that builds a real `TerminalStore` /
/// `ControlServer` would otherwise hit the live namespace and can clobber
/// the user's real `state.json`. We hit exactly that incident once.
///
/// `AppSupportNamespace.name` reads `ORCHESTRATOR_APP_SUPPORT_NAMESPACE`
/// ahead of the bundle name, so setting that env var (via `setenv`, which
/// `ProcessInfo.environment` reflects live) redirects all four roots
/// together. Idempotent — call it from `setUp`; the first call wins and the
/// rest are no-ops.
enum TestNamespaceIsolation {
    /// The namespace every OrchestratorCore test process persists under.
    /// A leaf of `~/Library/Application Support/` that is never the live
    /// `Orchestrator` tree nor the `OrchestratorTest` GUI-bundle tree.
    static let namespace = "OrchestratorCoreTests"

    private static var applied = false

    /// Install the env override. Safe to call repeatedly; only the first
    /// call has any effect. Must run before the test touches any
    /// persistence path (i.e. before constructing `TerminalStore`,
    /// resolving `ProjectSocketPath`, etc.).
    static func activate() {
        guard !applied else { return }
        setenv(AppSupportNamespace.overrideEnvVar, namespace, 1)
        applied = true
    }
}
