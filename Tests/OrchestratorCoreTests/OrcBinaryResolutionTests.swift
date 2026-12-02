import XCTest
@testable import OrchestratorCore

/// The `orc` a spawned agent's `--mcp-config` names: the one beside the
/// running executable first, so a test or dev bundle launched from an
/// Orchestrator terminal (which exports the live app's `ORCHESTRATOR_BIN`)
/// hands its agents its own tools; the env var only for runs without a
/// sibling (`swift run`, an adopted session); bare `orc` last.
final class OrcBinaryResolutionTests: XCTestCase {
    func testTheBundledSiblingOutranksAnInheritedEnvVar() {
        let env = ["ORCHESTRATOR_BIN": "/Applications/Orchestrator.app/Contents/MacOS/orc"]
        XCTAssertEqual(ProjectInitializer.resolveOrcBinary(sibling: "/tmp/OrchestratorTest.app/Contents/MacOS/orc", environment: env),
                       "/tmp/OrchestratorTest.app/Contents/MacOS/orc")
        // The live app: same path either way.
        XCTAssertEqual(ProjectInitializer.resolveOrcBinary(sibling: "/Applications/Orchestrator.app/Contents/MacOS/orc", environment: env),
                       "/Applications/Orchestrator.app/Contents/MacOS/orc")
    }

    func testTheEnvVarIsTheFallbackWithoutASibling() {
        XCTAssertEqual(ProjectInitializer.resolveOrcBinary(sibling: nil, environment: ["ORCHESTRATOR_BIN": "/opt/orc"]), "/opt/orc")
        XCTAssertEqual(ProjectInitializer.resolveOrcBinary(sibling: "", environment: ["ORCHESTRATOR_BIN": "/opt/orc"]), "/opt/orc")
        XCTAssertNil(ProjectInitializer.resolveOrcBinary(sibling: nil, environment: ["ORCHESTRATOR_BIN": ""]))
        XCTAssertNil(ProjectInitializer.resolveOrcBinary(sibling: nil, environment: [:]))
        // The installer and the initializer agree.
        XCTAssertEqual(BrowserExtensionInstaller.resolveOrcBinary(), ProjectInitializer.resolveOrcBinary(sibling: Shell.orcBinaryPath(), environment: ProcessInfo.processInfo.environment))
        XCTAssertEqual(ProjectInitializer.resolveOrcBinary(), BrowserExtensionInstaller.resolveOrcBinary() ?? "orc")
    }
}
