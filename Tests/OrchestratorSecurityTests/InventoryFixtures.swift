import Foundation
import XCTest
@testable import OrchestratorSecurity

/// `Fixtures/inventory/<dir>/<file>`: real lockfiles (this repo's
/// `Package.resolved`, lockfiles from projects on this Mac, public ones
/// from GitHub, trimmed where huge), OS databases extracted from local
/// images, the real `nix-store -qR ~/.nix-profile` output, and a few
/// hand-made files for the shapes the real ones don't exercise.
enum InventoryFixtures {
    static var root: URL {
        Bundle.module.resourceURL!.appendingPathComponent("Fixtures/inventory", isDirectory: true)
    }

    static func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }

    static func text(_ relative: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let data = FileManager.default.contents(atPath: url(relative).path) else {
            XCTFail("missing fixture \(relative)", file: file, line: line)
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func data(_ relative: String) -> Data {
        FileManager.default.contents(atPath: url(relative).path) ?? Data()
    }

    /// The lockfile and the manifest beside it, when the directory has one.
    static func pair(_ dir: String, lockfile: String, manifest: String?) -> (String, String?) {
        let lock = text("\(dir)/\(lockfile)")
        let man = manifest.map { text("\(dir)/\($0)") }
        return (lock, man)
    }

    /// Opt-in live tests (`CVE_LIVE=1`): they run the real docker /
    /// nix-store on this Mac.
    static var liveEnabled: Bool { ProcessInfo.processInfo.environment["CVE_LIVE"] == "1" }

    static let scope = InventoryScope.checkout(projectID: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, checkoutPath: "/repo")

    static func context(_ source: String) -> ParseContext { ParseContext(scope: scope, source: source) }

    /// A fresh temp directory, removed when the test case ends.
    static func temporaryDirectory(_ test: XCTestCase) -> String {
        let dir = NSTemporaryDirectory() + "cve-inventory-\(UUID().uuidString)"
        try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }

    static func write(_ text: String, to path: String) {
        try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// Writes an executable shell script.
    static func writeScript(_ body: String, to path: String) {
        write("#!/bin/sh\n" + body, to: path)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }
}

extension Array where Element == InventoryItem {
    func named(_ name: String) -> InventoryItem? { first { $0.name == name } }
    func version(of name: String) -> String? { named(name)?.version }
    var names: Set<String> { Set(map(\.name)) }
}
