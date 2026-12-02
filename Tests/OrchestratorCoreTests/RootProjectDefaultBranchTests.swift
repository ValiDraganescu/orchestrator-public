import Combine
import XCTest
@testable import OrchestratorCore

/// Round-trip tests for the additive optional `defaultBranch` field on
/// `PersistedRootV5` (PRD_18 / TASK_1). The invariants being guarded:
///
/// 1. The field encodes and decodes back to itself through the
///    JSONEncoder/JSONDecoder pair that `Persistence.save`/`load` use.
/// 2. The schema version is NOT bumped — `Persistence.currentSchemaVersion`
///    stays at 5. Adding an optional field is additive per CLAUDE.md's
///    "Schema versioning + migration discipline" section.
/// 3. A V5 JSON written by an older build (no `defaultBranch` key on the
///    root) still decodes as `.loaded` (not `.migrated`) with the field
///    `nil` on each root.
final class RootProjectDefaultBranchTests: XCTestCase {

    /// End-to-end: write a legacy-shaped V5 file to the on-disk
    /// `Persistence.fileURL` path, call `Persistence.load`, and assert
    /// the outcome is `.loaded` (NOT `.migrated`) with `defaultBranch ==
    /// nil` on the rehydrated root. This catches any future change that
    /// accidentally treats the missing field as a schema bump.
    func testPersistenceLoadOfLegacyV5ReturnsLoadedNotMigrated() throws {
        let legacyJSON = """
        {
          "schemaVersion": 5,
          "selectedID": null,
          "roots": [
            {
              "id": "22222222-2222-2222-2222-222222222222",
              "customTitle": null,
              "cwd": "/Users/test/legacy-load",
              "children": []
            }
          ]
        }
        """
        // Snapshot whatever is currently at fileURL so we can put it back
        // — we share the test bundle's Application Support dir with other
        // tests and the live test app.
        let fm = FileManager.default
        let url = Persistence.fileURL
        let snapshot: Data? = fm.fileExists(atPath: url.path)
            ? try? Data(contentsOf: url)
            : nil
        defer {
            if let snapshot {
                try? snapshot.write(to: url, options: .atomic)
            } else {
                try? fm.removeItem(at: url)
            }
        }

        try Data(legacyJSON.utf8).write(to: url, options: .atomic)

        switch Persistence.load() {
        case .loaded(let state):
            let root = try XCTUnwrap(state.roots.first)
            XCTAssertNil(root.defaultBranch)
            XCTAssertEqual(root.cwd, "/Users/test/legacy-load")
        case .migrated(_, let from):
            XCTFail("Expected .loaded for legacy V5; got .migrated(from: \(from)) — additive-field invariant broken")
        case .empty, .failed, .fromFuture:
            XCTFail("Expected .loaded; got a non-success outcome")
        }
    }

    /// Full save/load round-trip: mutate `RootProject.defaultBranch`,
    /// serialize via the same `PersistedRoot(...)` shape `Store.save`
    /// uses, persist, reload, assert the value comes back. Covers the
    /// AC: "Saving and reloading state.json round-trips the default-branch
    /// value."
    func testStateJSONRoundTripPreservesDefaultBranch() throws {
        let fm = FileManager.default
        let url = Persistence.fileURL
        let snapshot: Data? = fm.fileExists(atPath: url.path)
            ? try? Data(contentsOf: url)
            : nil
        defer {
            if let snapshot {
                try? snapshot.write(to: url, options: .atomic)
            } else {
                try? fm.removeItem(at: url)
            }
        }

        let rootID = UUID()
        let root = PersistedRootV5(
            id: rootID,
            customTitle: "Round-trip",
            cwd: "/tmp/round-trip",
            children: [],
            defaultBranch: "main"
        )
        let state = PersistedStateV5(schemaVersion: 5, roots: [root])
        Persistence.save(state)

        switch Persistence.load() {
        case .loaded(let reloaded):
            let r = try XCTUnwrap(reloaded.roots.first { $0.id == rootID })
            XCTAssertEqual(r.defaultBranch, "main")
        default:
            XCTFail("Expected .loaded outcome after save")
        }
    }
}
