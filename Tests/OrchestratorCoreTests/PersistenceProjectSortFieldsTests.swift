import XCTest
@testable import OrchestratorCore

/// Round-trip tests for the additive optional fields added for the
/// **Projects sidebar usage sort** (PRD_28 / TASK_1):
///   - `usageCount` / `lastSelectedAt` on `PersistedRootV5`
///   - `projectSortMode` / `projectManualOrder` on `PersistedStateV5`
///
/// The invariant being guarded: these are additive optionals — a
/// `state.json` written by a build that predates them must still decode,
/// with every new field `nil`, and `Persistence.currentSchemaVersion`
/// must NOT bump. Same additive-decode discipline used when
/// `defaultBranch` was added to `PersistedRootV5`.
final class PersistenceProjectSortFieldsTests: XCTestCase {

    /// A V5 state.json written before these fields existed (no
    /// `projectSortMode` / `projectManualOrder` keys, and a root with no
    /// `usageCount` / `lastSelectedAt`) must decode with all four `nil`.
    /// If this breaks, every user's existing state.json fails to load
    /// on upgrade.
    func testLegacyV5JSONWithoutNewFieldsDecodesAllNil() throws {
        let rootID = UUID()
        let legacyJSON = """
        {
          "schemaVersion": 5,
          "selectedID": null,
          "currentTab": "projects",
          "roots": [
            {
              "id": "\(rootID.uuidString)",
              "cwd": "/Users/test/projects/alpha",
              "children": []
            }
          ]
        }
        """
        let data = Data(legacyJSON.utf8)
        let decoded = try JSONDecoder().decode(PersistedStateV5.self, from: data)

        XCTAssertEqual(decoded.schemaVersion, 5)
        XCTAssertNil(decoded.projectSortMode)
        XCTAssertNil(decoded.projectManualOrder)

        let root = try XCTUnwrap(decoded.roots.first)
        XCTAssertEqual(root.id, rootID)
        XCTAssertNil(root.usageCount)
        XCTAssertNil(root.lastSelectedAt)
    }

}
