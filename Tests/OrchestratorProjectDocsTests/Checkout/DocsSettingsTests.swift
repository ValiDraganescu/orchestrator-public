import XCTest
import OrchestratorShared
@testable import OrchestratorProjectDocs

final class DocsSettingsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("orc-docs-settings-\(UUID().uuidString.prefix(8))", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testDefaultsWhenNothingIsSaved() {
        XCTAssertEqual(DocsSettings.load(projectID: UUID(), directory: directory), DocsSettings(folder: "project-docs"))
    }

    func testSaveThenLoad() throws {
        let project = UUID()
        try DocsSettings(folder: "project/docs/").save(projectID: project, directory: directory)
        XCTAssertEqual(DocsSettings.load(projectID: project, directory: directory).folder, "project/docs")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("\(project.uuidString).json").path))
        // Another project is not affected.
        XCTAssertEqual(DocsSettings.load(projectID: UUID(), directory: directory).folder, "project-docs")
    }

    func testFileLivesUnderTheNamespaceInAppSupport() {
        let project = UUID()
        let path = DocsSettings.url(projectID: project).path
        XCTAssertTrue(path.hasSuffix("/\(AppSupportNamespace.name)/project-docs/\(project.uuidString).json"), path)
    }

    func testAFolderThatLeavesTheCheckoutIsRefused() {
        for folder in ["", "  ", "/etc", "../docs", "docs/../..", ".git", "docs/.git", "~/docs", "-rf", "do*cs"] {
            XCTAssertNil(DocsSettings.normalizedFolder(folder), folder)
            XCTAssertThrowsError(try DocsSettings(folder: folder).save(projectID: UUID(), directory: directory), folder) {
                XCTAssertEqual($0 as? DocsCheckoutError, .invalidFolder(folder))
            }
        }
        XCTAssertEqual(DocsSettings.normalizedFolder(" docs/ "), "docs")
        XCTAssertEqual(DocsSettings.normalizedFolder("project docs/site"), "project docs/site")
    }

    func testAnUnreadableOrOddFileFallsBackToTheDefault() throws {
        let project = UUID()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = DocsSettings.url(projectID: project, directory: directory)
        try Data("not json".utf8).write(to: file)
        XCTAssertEqual(DocsSettings.load(projectID: project, directory: directory).folder, "project-docs")
        try Data(#"{"folder": "../elsewhere", "later": 1}"#.utf8).write(to: file)
        XCTAssertEqual(DocsSettings.load(projectID: project, directory: directory).folder, "project-docs")
        try Data("{}".utf8).write(to: file)
        XCTAssertEqual(DocsSettings.load(projectID: project, directory: directory).folder, "project-docs")
    }
}
