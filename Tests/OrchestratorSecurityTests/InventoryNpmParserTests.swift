import XCTest
@testable import OrchestratorSecurity

/// The npm-family lockfiles: pnpm v6/v9, package-lock v2/v3, yarn v1 and
/// berry, bun.lock.
final class InventoryNpmParserTests: XCTestCase {
    private let ctx = InventoryFixtures.context("pnpm-lock.yaml")

    // MARK: pnpm

    func testPnpmV9RealLockfile() throws {
        let (lock, manifest) = InventoryFixtures.pair("pnpm-v9", lockfile: "pnpm-lock.yaml", manifest: "package.json")
        let items = try PnpmLockParser.parse(lock, manifest: manifest, context: ctx)
        // 68 entries under `packages:`.
        XCTAssertEqual(items.count, 68)
        XCTAssertTrue(items.allSatisfy { $0.ecosystem == .npm && $0.source == "pnpm-lock.yaml" && $0.scope == InventoryFixtures.scope })
        let three = try XCTUnwrap(items.named("three"))
        XCTAssertEqual(three.version, "0.185.1")
        XCTAssertTrue(three.direct)
        XCTAssertNil(three.depPath)
        XCTAssertEqual(items.version(of: "@types/three"), "0.185.4")
        XCTAssertTrue(try XCTUnwrap(items.named("vite")).direct)
        let binding = try XCTUnwrap(items.named("@rolldown/binding-darwin-arm64"))
        XCTAssertFalse(binding.direct)
        XCTAssertEqual(binding.version, "1.2.3")
        // A transitive package has a path from a direct dependency.
        XCTAssertTrue(items.contains { !$0.direct && $0.depPath?.hasPrefix("vite › ") == true }, "transitive deps carry a path")
    }

    func testPnpmV9WorkspaceImportersPeersAliasesAndPaths() throws {
        let lock = InventoryFixtures.text("pnpm-v9-workspace/pnpm-lock.yaml")
        let items = try PnpmLockParser.parse(lock, context: ctx)
        XCTAssertEqual(items.names, ["@swc/helpers", "next", "react", "react-dom", "typescript", "undici", "vitest"])
        // Direct in any importer (root or apps/web).
        XCTAssertTrue(try XCTUnwrap(items.named("next")).direct)
        XCTAssertTrue(try XCTUnwrap(items.named("typescript")).direct)
        XCTAssertTrue(try XCTUnwrap(items.named("vitest")).direct)
        // Peer suffixes stripped from versions, graph followed through snapshots.
        let undici = try XCTUnwrap(items.named("undici"))
        XCTAssertEqual(undici.version, "6.19.8")
        XCTAssertFalse(undici.direct)
        XCTAssertEqual(undici.depPath, "next › @swc/helpers › undici")
        XCTAssertEqual(items.named("react-dom")?.depPath, "next › react-dom")
        // `link:` workspace packages are not items.
        XCTAssertNil(items.named("@repo/ui"))
    }

    func testPnpmV6RealLockfile() throws {
        let (lock, manifest) = InventoryFixtures.pair("pnpm-v6", lockfile: "pnpm-lock.yaml", manifest: "package.json")
        let items = try PnpmLockParser.parse(lock, manifest: manifest, context: ctx)
        XCTAssertEqual(items.count, 7)
        XCTAssertEqual(items.version(of: "@alloc/quick-lru"), "5.2.0")
        let browser = try XCTUnwrap(items.named("@aws-crypto/sha256-browser"))
        XCTAssertEqual(browser.version, "3.0.0")
        XCTAssertFalse(browser.direct)
    }

    func testPnpmKeyShapes() {
        func key(_ s: String) -> String? { PnpmLockParser.splitKey(s).map { "\($0.0)|\($0.1)" } }
        XCTAssertEqual(key("/@scope/name@1.2.3(react@19.0.0)"), "@scope/name|1.2.3")
        XCTAssertEqual(key("name@1.2.3"), "name|1.2.3")
        XCTAssertEqual(key("/name/1.2.3"), "name|1.2.3")
        XCTAssertEqual(key("/@s/name/1.2.3"), "@s/name|1.2.3")
        XCTAssertNil(PnpmLockParser.graphKey(name: "ui", versionSpec: "link:../ui"))
        XCTAssertEqual(PnpmLockParser.graphKey(name: "alias", versionSpec: "@real/pkg@2.0.0(x@1)"), "@real/pkg@2.0.0")
    }

    func testPnpmRejectsOtherFiles() {
        XCTAssertThrowsError(try PnpmLockParser.parse("services:\n  db:\n    image: x\n"))
    }

    // MARK: npm

    func testNpmV3RealLockfileNestedPaths() throws {
        let (lock, manifest) = InventoryFixtures.pair("npm-v3", lockfile: "package-lock.json", manifest: "package.json")
        let items = try NpmLockParser.parse(lock, manifest: manifest, context: InventoryFixtures.context("package-lock.json"))
        // 136 `node_modules/…` entries, fewer unique name@version after dedup.
        XCTAssertGreaterThan(items.count, 120)
        XCTAssertLessThanOrEqual(items.count, 136)
        let chart = try XCTUnwrap(items.named("chart.js"))
        XCTAssertTrue(chart.direct)
        XCTAssertNil(chart.depPath)
        XCTAssertTrue(try XCTUnwrap(items.named("typescript")).direct)
        let nested = try XCTUnwrap(items.first { $0.name == "content-type" && $0.version == "2.1.0" })
        XCTAssertEqual(nested.depPath, "body-parser › content-type")
        XCTAssertFalse(nested.direct)
    }

    func testNpmV2HandMadeLockfile() throws {
        let items = try NpmLockParser.parse(InventoryFixtures.text("npm-v2/package-lock.json"))
        XCTAssertEqual(items.names, ["express", "body-parser", "qs", "cookie", "typescript"])
        XCTAssertTrue(try XCTUnwrap(items.named("express")).direct)
        XCTAssertFalse(try XCTUnwrap(items.named("cookie")).direct)
        XCTAssertEqual(items.named("qs")?.depPath, "body-parser › qs")
        XCTAssertEqual(items.version(of: "typescript"), "5.4.5")
    }

    func testNpmPathSegments() {
        XCTAssertEqual(NpmLockParser.pathSegments("node_modules/a"), ["a"])
        XCTAssertEqual(NpmLockParser.pathSegments("node_modules/a/node_modules/@s/b"), ["a", "@s/b"])
        XCTAssertEqual(NpmLockParser.pathSegments("packages/ui"), [])
        XCTAssertEqual(NpmLockParser.pathSegments("packages/ui/node_modules/c"), ["c"])
    }

    func testNpmRejectsV1() {
        XCTAssertThrowsError(try NpmLockParser.parse("{\"lockfileVersion\": 1, \"dependencies\": {}}"))
    }

    // MARK: yarn

    func testYarnV1RealLockfile() throws {
        let (lock, manifest) = InventoryFixtures.pair("yarn-v1", lockfile: "yarn.lock", manifest: "package.json")
        let items = try YarnLockParser.parse(lock, manifest: manifest, context: InventoryFixtures.context("yarn.lock"))
        XCTAssertEqual(items.count, 20)
        XCTAssertEqual(items.version(of: "2-thenable"), "1.0.0")
        XCTAssertEqual(items.version(of: "@algolia/cache-common"), "4.14.2")
        XCTAssertTrue(items.allSatisfy { !$0.name.contains("@^") })
    }

    func testYarnBerryRealLockfile() throws {
        let (lock, manifest) = InventoryFixtures.pair("yarn-berry", lockfile: "yarn.lock", manifest: "package.json")
        let items = try YarnLockParser.parse(lock, manifest: manifest, context: InventoryFixtures.context("yarn.lock"))
        XCTAssertEqual(items.count, 21)
        XCTAssertEqual(items.version(of: "@aashutoshrathi/word-wrap"), "1.2.6")
        XCTAssertEqual(items.version(of: "@actions/core"), "1.2.6")
        XCTAssertFalse(items.contains { $0.name.contains("npm:") })
    }

    func testYarnBerrySkipsWorkspacesAndUsesResolutionName() throws {
        let lock = """
        __metadata:
          version: 8

        "@acme/app@workspace:apps/app":
          version: 0.0.0-use.local
          resolution: "@acme/app@workspace:apps/app"
          languageName: unknown
          linkType: soft

        "string-width-cjs@npm:string-width@^4.2.0":
          version: 4.2.3
          resolution: "string-width@npm:4.2.3"
          languageName: node
          linkType: hard
        """
        let items = try YarnLockParser.parse(lock, manifest: "{\"dependencies\":{\"string-width-cjs\":\"npm:string-width@^4.2.0\"}}")
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].name, "string-width")
        XCTAssertEqual(items[0].version, "4.2.3")
    }

    // MARK: bun

    func testBunRealLockfile() throws {
        let (lock, manifest) = InventoryFixtures.pair("bun", lockfile: "bun.lock", manifest: "package.json")
        let items = try BunLockParser.parse(lock, manifest: manifest, context: InventoryFixtures.context("bun.lock"))
        // 291 package entries; nested duplicates of the same version fold.
        XCTAssertGreaterThan(items.count, 250)
        XCTAssertEqual(items.version(of: "@ark/schema"), "0.55.0")
        XCTAssertTrue(try XCTUnwrap(items.named("zod")).direct)
        XCTAssertFalse(try XCTUnwrap(items.named("@ark/util")).direct)
        // The hoisted cookie 1.1.1 is direct; the nested copy under @types/cookie is 1.1.0 with a path.
        let cookies = items.filter { $0.name == "cookie" }
        XCTAssertEqual(cookies.map(\.version).sorted(), ["1.1.0", "1.1.1"])
        XCTAssertTrue(try XCTUnwrap(cookies.first { $0.version == "1.1.1" }).direct)
        XCTAssertEqual(cookies.first { $0.version == "1.1.0" }?.depPath, "@types/cookie › cookie")
    }

    func testBunNestedSegments() {
        XCTAssertEqual(BunLockParser.nestedSegments("a/b"), ["a", "b"])
        XCTAssertEqual(BunLockParser.nestedSegments("@s/a/b"), ["@s/a", "b"])
        XCTAssertEqual(BunLockParser.nestedSegments("a/@s/b"), ["a", "@s/b"])
    }

    func testBunJSONCRelaxations() throws {
        let text = """
        {
          // bun writes comments and trailing commas
          "lockfileVersion": 1,
          "workspaces": { "": { "name": "x", "dependencies": { "left-pad": "^1", }, }, },
          "packages": {
            "left-pad": ["left-pad@1.3.0", "", {}, "sha512-x"],
            "left-pad/ansi-styles": ["ansi-styles@3.2.1", "", {}, "sha512-y"],
            "ws": ["ws@workspace:packages/ws"],
          },
        }
        """
        let items = try BunLockParser.parse(text)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].name, "left-pad")
        XCTAssertTrue(items[0].direct)
        XCTAssertEqual(items[1].name, "ansi-styles")
        XCTAssertEqual(items[1].depPath, "left-pad › ansi-styles")
        XCTAssertFalse(items[1].direct)
    }

    // MARK: manifest + dispatcher

    func testPackageJSONDirectNames() {
        let names = ManifestDependencies.packageJSON(InventoryFixtures.text("pnpm-v9/package.json"))
        XCTAssertEqual(names, ["three", "@types/three", "typescript", "vite"])
    }

    func testDispatcherRoutesEveryKind() throws {
        let pnpm = try LockfileParsers.parse(kind: .pnpm, text: InventoryFixtures.text("pnpm-v9/pnpm-lock.yaml"), manifest: nil, context: ctx)
        XCTAssertFalse(pnpm.isEmpty)
        XCTAssertThrowsError(try LockfileParsers.parse(kind: .npm, text: "nope", manifest: nil, context: ctx))
    }
}
