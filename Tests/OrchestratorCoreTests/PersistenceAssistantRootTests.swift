import XCTest
@testable import OrchestratorCore

/// Round-trip tests for the additive optional `assistantRoot` field on
/// `PersistedStateV5` (the ⌘4 Assistant tab's dedicated session tree).
///
/// Invariant guarded: `assistantRoot` is an additive optional — a
/// `state.json` written by a build that predates the Assistant tab must
/// still decode (field `nil`), and `Persistence.currentSchemaVersion`
/// must NOT bump. Same discipline as the PRD_28 sort fields.
final class PersistenceAssistantRootTests: XCTestCase {

    /// A V5 state.json without the `assistantRoot` key decodes with the
    /// field nil (assistant never visited).
    func testLegacyV5JSONWithoutAssistantRootDecodesNil() throws {
        let legacyJSON = """
        {
          "schemaVersion": 5,
          "selectedID": null,
          "roots": [
            { "id": "\(UUID().uuidString)", "cwd": "/tmp/p", "children": [] }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(PersistedStateV5.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.assistantRoot)
    }

}
