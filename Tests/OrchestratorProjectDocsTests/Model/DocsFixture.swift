import Foundation
import XCTest

/// A throwaway docs folder in the temp directory, removed when the test ends.
final class DocsFixture {
    let docs: URL

    init(_ test: XCTestCase) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-docs-\(UUID().uuidString)", isDirectory: true)
        docs = root.appendingPathComponent("docs", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    func put(_ path: String, _ text: String = "") -> URL {
        let url = docs.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    func read(_ path: String) -> String? {
        (try? Data(contentsOf: docs.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: docs.appendingPathComponent(path).path)
    }
}

/// A knowledge document's text, as the Node tests build it.
func knowledgeText(_ title: String, summary: String = "S.", area: String = "dev", body: String = "") -> String {
    "---\nsummary: \(summary)\narea: \(area)\n---\n# \(title)\n\n\(body)"
}
