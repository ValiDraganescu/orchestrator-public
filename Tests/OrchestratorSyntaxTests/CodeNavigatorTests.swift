import XCTest
@testable import OrchestratorSyntax

final class CodeNavigatorTests: XCTestCase {
    private var root: String!

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("codenav-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        root = (root as NSString).resolvingSymlinksInPath
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    @discardableResult
    private func write(_ relative: String, _ text: String) throws -> String {
        let path = (root as NSString).appendingPathComponent(relative)
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    private func files() -> [String] {
        let enumerator = FileManager.default.enumerator(atPath: root)!
        return (enumerator.allObjects as! [String]).filter { !$0.hasPrefix("node_modules") || true }.filter {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent($0), isDirectory: &isDir)
            return !isDir.boolValue
        }
    }

    private func offset(of needle: String, in text: String, occurrence: Int = 0) -> Int {
        let ns = text as NSString
        var from = 0
        var found = NSRange(location: NSNotFound, length: 0)
        for _ in 0...occurrence {
            found = ns.range(of: needle, range: NSRange(location: from, length: ns.length - from))
            from = NSMaxRange(found)
        }
        precondition(found.location != NSNotFound, "\(needle) not in text")
        return found.location + 1
    }

    // MARK: Queries

    func testEveryNavigationQueryCompiles() throws {
        for language in SyntaxLanguage.allCases {
            guard let nav = NavigationLanguage.of(language) else { continue }
            XCTAssertNoThrow(try nav.definitionsQuery(), "\(language.rawValue)/navigation.scm")
        }
    }

    // MARK: Symbols (TypeScript)

    func testImportedConstantFindsItsDeclarationAndUsages() throws {
        try write("src/status.ts", """
        export const BOOKING_STATUS = { SEATED: 'seated', DONE: 'done' } as const;
        export type Status = keyof typeof BOOKING_STATUS;
        """)
        let mapper = """
        import { BOOKING_STATUS } from './status';

        export const map = (status: string) => {
          switch (status) {
            case BOOKING_STATUS.SEATED:
              return BOOKING_STATUS.DONE;
          }
        };
        """
        let mapperPath = try write("src/mapper.ts", mapper)
        // Same name, unrelated: declared locally, never imported.
        try write("src/other.ts", "const BOOKING_STATUS = 1;\nconsole.log(BOOKING_STATUS);\n")

        let target = CodeNavigator.target(at: offset(of: "BOOKING_STATUS.SEATED", in: mapper), in: mapper, path: mapperPath, root: root, files: files())
        guard case .symbol(let query) = target else { return XCTFail("\(target)") }
        XCTAssertEqual(query.name, "BOOKING_STATUS")
        XCTAssertEqual(query.importSpec, "./status")

        let result = CodeNavigator.search(query, text: mapper, root: root, files: files())
        XCTAssertEqual(result.declarations.map(\.relativePath), ["src/status.ts"])
        XCTAssertEqual(result.declarations.first?.line, 1)
        XCTAssertEqual(result.declarations.first?.kind, "variable")
        // mapper: the import + two uses; status.ts: `typeof BOOKING_STATUS`.
        XCTAssertEqual(Set(result.usages.map(\.relativePath)), ["src/mapper.ts", "src/status.ts"])
        XCTAssertEqual(result.usages.filter { $0.relativePath == "src/mapper.ts" }.count, 3)
        XCTAssertFalse(result.usages.contains { $0.relativePath == "src/other.ts" })
    }

    func testParameterIsLocalToItsFunction() throws {
        let text = """
        function a(status: string) { return status.trim(); }
        function b(status: number) { return status + 1; }
        """
        let path = try write("src/params.ts", text)
        let target = CodeNavigator.target(at: offset(of: "status.trim", in: text), in: text, path: path, root: root, files: files())
        guard case .symbol(let query) = target else { return XCTFail("\(target)") }
        let result = CodeNavigator.search(query, text: text, root: root, files: files())
        XCTAssertTrue(result.isLocal)
        XCTAssertEqual(result.declarations.count, 1)
        XCTAssertEqual(result.declarations.first?.kind, "parameter")
        XCTAssertEqual(result.usages.count, 1)
        XCTAssertEqual(result.usages.first?.line, 1)
    }

    func testEnumMemberAndPreview() throws {
        let text = "enum Color {\n  Red,\n  Green = 'g',\n}\nconst c = Color.Green;\n"
        let path = try write("src/color.ts", text)
        let target = CodeNavigator.target(at: offset(of: "Color.Green", in: text) + 7, in: text, path: path, root: root, files: files())
        guard case .symbol(let query) = target else { return XCTFail("\(target)") }
        XCTAssertEqual(query.name, "Green")
        let result = CodeNavigator.search(query, text: text, root: root, files: files())
        XCTAssertEqual(result.declarations.first?.line, 3)
        XCTAssertEqual(result.declarations.first?.kind, "member")
        let usage = try XCTUnwrap(result.usages.first)
        XCTAssertEqual(usage.line, 5)
        XCTAssertEqual((usage.preview as NSString).substring(with: usage.previewMatch), "Green")
    }

    // MARK: Files (imports)

    func testRelativeImportOpensTheFile() throws {
        let target = try write("src/booking-area.ts", "export const pick = 1;\n")
        let text = "import { pick } from './booking-area';\n"
        let path = try write("src/service.ts", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "booking-area", in: text), in: text, path: path, root: root, files: files()), .file(target))
    }

    func testESMJsExtensionFindsTheTsSource() throws {
        let target = try write("src/a.ts", "export {}\n")
        let text = "export * from './a.js';\n"
        let path = try write("src/index.ts", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "a.js", in: text), in: text, path: path, root: root, files: files()), .file(target))
    }

    func testTSConfigPathsAlias() throws {
        try write("tsconfig.json", """
        {
          // comments are allowed
          "compilerOptions": { "baseUrl": ".", "paths": { "@/*": ["src/*"], }, },
        }
        """)
        let target = try write("src/lib/util/index.ts", "export {}\n")
        let text = "import { x } from '@/lib/util';\n"
        let path = try write("app/page.ts", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "@/lib", in: text), in: text, path: path, root: root, files: files()), .file(target))
    }

    func testNodeModulesPackageTypes() throws {
        try write("node_modules/zod/package.json", #"{ "name": "zod", "types": "./lib/index.d.ts", "main": "./lib/index.js" }"#)
        let target = try write("node_modules/zod/lib/index.d.ts", "export {}\n")
        let text = "import { z } from 'zod';\n"
        let path = try write("src/schema.ts", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "zod", in: text), in: text, path: path, root: root, files: files()), .file(target))
    }

    func testRequireCall() throws {
        let target = try write("lib/config.js", "module.exports = {}\n")
        let text = "const config = require('../lib/config');\n"
        let path = try write("bin/run.js", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "lib/config", in: text), in: text, path: path, root: root, files: files()), .file(target))
    }

    func testUnresolvedImportSaysSo() throws {
        let text = "import x from './missing';\n"
        let path = try write("src/a.ts", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "missing", in: text), in: text, path: path, root: root, files: files()), .unresolved("./missing"))
    }

    func testPythonModules() throws {
        let models = try write("app/models.py", "class Booking:\n    pass\n")
        let pkg = try write("app/services/__init__.py", "")
        let text = "from .models import Booking\nimport app.services\n"
        let path = try write("app/views.py", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "models", in: text), in: text, path: path, root: root, files: files()), .file(models))
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "services", in: text), in: text, path: path, root: root, files: files()), .file(pkg))
        // The imported name is a symbol, narrowed to the module.
        let target = CodeNavigator.target(at: offset(of: "Booking", in: text), in: text, path: path, root: root, files: files())
        guard case .symbol(let query) = target else { return XCTFail("\(target)") }
        let result = CodeNavigator.search(query, text: text, root: root, files: files())
        XCTAssertEqual(result.declarations.map(\.relativePath), ["app/models.py"])
    }

    func testGoImportOpensThePackage() throws {
        try write("go.mod", "module example.com/shop\n\ngo 1.22\n")
        let target = try write("internal/cart/cart.go", "package cart\n")
        try write("internal/cart/cart_test.go", "package cart\n")
        let text = "package main\n\nimport \"example.com/shop/internal/cart\"\n"
        let path = try write("cmd/main.go", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "internal/cart", in: text), in: text, path: path, root: root, files: files()), .file(target))
    }

    func testRustModDeclaration() throws {
        let target = try write("src/parser.rs", "pub fn parse() {}\n")
        let text = "mod parser;\nfn main() { parser::parse(); }\n"
        let path = try write("src/main.rs", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "parser;", in: text), in: text, path: path, root: root, files: files()), .file(target))
    }

    func testFileNameInACommentOrMarkdown() throws {
        let target = try write("src/server/mozrest-mappers.ts", "export {}\n")
        let text = "// see mozrest-mappers.ts for the reverse mapping\nconst x = 1;\n"
        let path = try write("src/a.ts", text)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "mozrest", in: text), in: text, path: path, root: root, files: files()), .file(target))
        let md = "Read [the mappers](src/server/mozrest-mappers.ts).\n"
        let mdPath = try write("README.md", md)
        XCTAssertEqual(CodeNavigator.target(at: offset(of: "server", in: md), in: md, path: mdPath, root: root, files: files()), .file(target))
    }

    // MARK: Other languages

    func testSwiftGoRustPythonDeclarations() throws {
        let cases: [(String, String, String, String)] = [
            ("Sources/A.swift", "struct Cart { var total: Int }\nfunc pay(_ c: Cart) { print(c.total) }\n", "Cart)", "Cart"),
            ("pkg/a.go", "package pkg\n\ntype Cart struct{ Total int }\n\nfunc Pay(c Cart) int { return c.Total }\n", "Cart)", "Cart"),
            ("src/lib.rs", "pub struct Cart { total: u32 }\npub fn pay(c: Cart) -> u32 { c.total }\n", "Cart)", "Cart"),
            ("svc.py", "def pay(cart):\n    return total(cart)\n\ndef total(c):\n    return 1\n", "total(cart", "total"),
        ]
        for (relative, text, needle, name) in cases {
            let path = try write(relative, text)
            let target = CodeNavigator.target(at: offset(of: needle, in: text), in: text, path: path, root: root, files: files())
            guard case .symbol(let query) = target else { XCTFail("\(relative): \(target)"); continue }
            XCTAssertEqual(query.name, name, relative)
            let result = CodeNavigator.search(query, text: text, root: root, files: files())
            XCTAssertEqual(result.declarations.count, 1, "\(relative): \(result.declarations)")
            XCTAssertGreaterThanOrEqual(result.usages.count, 1, relative)
        }
    }

    func testContainsWordRespectsBoundaries() {
        let data = Data("let BOOKING_STATUS_X = 1; foo(BOOKING_STATUS)".utf8)
        XCTAssertTrue(CodeNavigator.containsWord(Array("BOOKING_STATUS".utf8), in: data))
        XCTAssertFalse(CodeNavigator.containsWord(Array("STATUS".utf8), in: data))
    }
}
