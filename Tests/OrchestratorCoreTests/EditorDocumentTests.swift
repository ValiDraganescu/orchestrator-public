import Foundation
import XCTest
@testable import OrchestratorCore

@MainActor
final class EditorDocumentTests: XCTestCase {
    private var dir = ""

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("editordoc-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func file(_ name: String, _ text: String) throws -> String {
        let path = dir + "/" + name
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    private func disk(_ path: String) -> String {
        (try? String(contentsOfFile: path, encoding: .utf8)) ?? "<missing>"
    }

    /// An agent's write, with a distinct mtime from anything before it.
    private func agentWrites(_ path: String, _ text: String) throws {
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: path)
    }

    func testOpeningNeverWritesAndAutosaveWritesAfterTheDelay() async throws {
        let path = try file("a.swift", "let a = 1\n")
        let doc = EditorDocument(saveDelayNanoseconds: 50_000_000)
        doc.open(path, editable: true)
        XCTAssertEqual(doc.text, "let a = 1\n")
        XCTAssertFalse(doc.hasUnsavedEdits)
        doc.text = "let a = 2\n"
        XCTAssertEqual(disk(path), "let a = 1\n", "debounced")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(disk(path), "let a = 2\n")
        XCTAssertFalse(doc.hasUnsavedEdits)
    }

    func testSwitchingFilesFlushesThePendingEdit() throws {
        let a = try file("a.txt", "one")
        let b = try file("b.txt", "two")
        let doc = EditorDocument(saveDelayNanoseconds: 10_000_000_000)
        doc.open(a, editable: true)
        doc.text = "one edited"
        doc.open(b, editable: true)
        XCTAssertEqual(disk(a), "one edited", "not lost to the debounce")
        XCTAssertEqual(doc.text, "two")
        doc.text = "two edited"
        doc.flush()
        XCTAssertEqual(disk(b), "two edited")
    }

    func testAnOutsideChangeReloadsWhenThereAreNoEdits() throws {
        let path = try file("a.txt", "v1")
        let doc = EditorDocument()
        doc.open(path, editable: true)
        let generation = doc.reloadGeneration
        XCTAssertFalse(doc.checkDisk(), "nothing changed")
        try agentWrites(path, "v2 from the agent")
        XCTAssertTrue(doc.checkDisk())
        XCTAssertEqual(doc.text, "v2 from the agent")
        XCTAssertEqual(doc.reloadGeneration, generation + 1)
        XCTAssertEqual(doc.diskState, .inSync)
        XCTAssertFalse(doc.hasUnsavedEdits)
    }

    func testAnOutsideChangeUnderUnsavedEditsIsAConflictAndAutosaveStops() throws {
        let path = try file("a.txt", "v1")
        let doc = EditorDocument(saveDelayNanoseconds: 10_000_000_000)
        doc.open(path, editable: true)
        doc.text = "v1 + my edit"
        try agentWrites(path, "v2 from the agent")
        doc.checkDisk()
        XCTAssertEqual(doc.diskState, .conflict)
        XCTAssertEqual(doc.text, "v1 + my edit", "the user's text stays")
        doc.text = "v1 + more of my edit"
        doc.flush()
        XCTAssertEqual(disk(path), "v2 from the agent", "autosave doesn't overwrite")

        doc.keepMine()
        XCTAssertEqual(disk(path), "v1 + more of my edit")
        XCTAssertEqual(doc.diskState, .inSync)

        doc.text = "another edit"
        try agentWrites(path, "v3 from the agent")
        doc.checkDisk()
        doc.reloadFromDisk()
        XCTAssertEqual(doc.text, "v3 from the agent")
        XCTAssertEqual(doc.diskState, .inSync)
        XCTAssertFalse(doc.hasUnsavedEdits)
    }

    func testAFlushThatRacesAnOutsideWriteDoesNotOverwriteIt() throws {
        let path = try file("a.txt", "v1")
        let doc = EditorDocument(saveDelayNanoseconds: 10_000_000_000)
        doc.open(path, editable: true)
        doc.text = "mine"
        // The agent writes between two polls; the save notices first.
        try agentWrites(path, "theirs")
        doc.flush()
        XCTAssertEqual(disk(path), "theirs")
        XCTAssertEqual(doc.diskState, .conflict)
    }

    func testTouchOnlyAndSameTextAreNotConflicts() throws {
        let path = try file("a.txt", "v1")
        let doc = EditorDocument(saveDelayNanoseconds: 10_000_000_000)
        doc.open(path, editable: true)
        doc.text = "v1 edited"
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: path)
        doc.checkDisk()
        XCTAssertEqual(doc.diskState, .inSync, "a touch keeps the edit savable")
        doc.flush()
        XCTAssertEqual(disk(path), "v1 edited")

        doc.text = "same text"
        try agentWrites(path, "same text")
        doc.checkDisk()
        XCTAssertEqual(doc.diskState, .inSync)
        XCTAssertFalse(doc.hasUnsavedEdits)
    }

    func testADeletedFileIsNotRecreatedByAutosave() throws {
        let path = try file("a.txt", "v1")
        let doc = EditorDocument(saveDelayNanoseconds: 10_000_000_000)
        doc.open(path, editable: true)
        doc.text = "edited"
        try FileManager.default.removeItem(atPath: path)
        doc.checkDisk()
        XCTAssertEqual(doc.diskState, .deleted)
        doc.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        doc.keepMine()
        XCTAssertEqual(disk(path), "edited", "Save Again brings it back")
    }

    func testLargeAndBinaryFilesAreReadOnlyAndMediaOnlyTracksTheStamp() throws {
        let big = try file("big.log", String(repeating: "x", count: EditorDocument.maxEditableBytes + 1))
        let doc = EditorDocument()
        doc.open(big, editable: true)
        XCTAssertTrue(doc.tooLarge)
        doc.text = "nope"
        doc.flush()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: big)[.size] as? Int, EditorDocument.maxEditableBytes + 1)

        let binary = dir + "/b.bin"
        try Data([0xff, 0xfe, 0x00, 0x81]).write(to: URL(fileURLWithPath: binary))
        doc.open(binary, editable: true)
        XCTAssertTrue(doc.loadFailed)

        let image = try file("p.png", "not really a png")
        doc.open(image, editable: false)
        XCTAssertEqual(doc.text, "")
        try agentWrites(image, "re-rendered")
        XCTAssertTrue(doc.checkDisk(), "the preview reloads")
        XCTAssertEqual(doc.diskState, .inSync)
    }

    // MARK: Undo

    /// One registration per event, as a click or a menu item would group it.
    private func step(_ doc: EditorDocument, _ body: () -> Void) {
        doc.undoManager.beginUndoGrouping()
        body()
        doc.undoManager.endUndoGrouping()
    }

    func testReplaceTextIsOneUndoableStepOnTheFilesStack() throws {
        let path = try file("t.csv", "a,b\n1,2\n")
        let doc = EditorDocument(saveDelayNanoseconds: 10_000_000_000)
        doc.open(path, editable: true)
        doc.undoManager.groupsByEvent = false
        step(doc) { doc.replaceText("a,b\n1,3\n", actionName: "Edit Cell") }
        XCTAssertEqual(doc.undoManager.undoActionName, "Edit Cell")
        doc.undoManager.undo()
        XCTAssertEqual(doc.text, "a,b\n1,2\n")
        XCTAssertTrue(doc.undoManager.canRedo)
        doc.undoManager.redo()
        XCTAssertEqual(doc.text, "a,b\n1,3\n")
    }

    func testOpeningAnotherFileClearsTheUndoStack() throws {
        let a = try file("a.txt", "one")
        let b = try file("b.txt", "two")
        let doc = EditorDocument(saveDelayNanoseconds: 10_000_000_000)
        doc.open(a, editable: true)
        doc.undoManager.groupsByEvent = false
        step(doc) { doc.replaceText("uno", actionName: "Format JSON") }
        XCTAssertTrue(doc.undoManager.canUndo)
        doc.open(b, editable: true)
        XCTAssertFalse(doc.undoManager.canUndo, "an undo must never write a's text into b")
    }

    func testTakingTheDisksTextClearsTheUndoStack() throws {
        let path = try file("a.txt", "one")
        let doc = EditorDocument(saveDelayNanoseconds: 10_000_000_000)
        doc.open(path, editable: true)
        doc.undoManager.groupsByEvent = false
        step(doc) { doc.replaceText("two", actionName: "Edit Cell") }
        try agentWrites(path, "three")
        doc.checkDisk()
        doc.reloadFromDisk()
        XCTAssertEqual(doc.text, "three")
        XCTAssertFalse(doc.undoManager.canUndo)
    }
}
