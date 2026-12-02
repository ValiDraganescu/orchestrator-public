import XCTest
@testable import OrchestratorSecurity

/// Package.resolved, go.mod, Cargo.lock, uv.lock, poetry.lock,
/// requirements*.txt, Gemfile.lock, composer.lock.
final class InventoryOtherParserTests: XCTestCase {
    // MARK: Swift

    func testPackageResolvedV2ThisRepo() throws {
        let items = try PackageResolvedParser.parse(InventoryFixtures.text("swift/Package.resolved"),
                                                    context: InventoryFixtures.context("Package.resolved"))
        // 27 pins, two of them revision-only (SwiftTreeSitter, tree-sitter-sql).
        XCTAssertEqual(items.count, 25)
        XCTAssertNil(items.named("https://github.com/ChimeHQ/SwiftTreeSitter"))
        XCTAssertTrue(items.allSatisfy { $0.ecosystem == .swiftURL && !$0.direct })
        let crypto = try XCTUnwrap(items.named("https://github.com/krzyzanowskim/CryptoSwift"))
        XCTAssertEqual(crypto.version, "1.10.0")
        XCTAssertEqual(items.version(of: "https://github.com/ChimeHQ/Rearrange"), "2.1.1")
        XCTAssertFalse(items.contains { $0.name.hasSuffix(".git") })
    }

    func testPackageResolvedV1Shape() throws {
        let items = try PackageResolvedParser.parse(InventoryFixtures.text("swift-v1/Package.resolved"))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].name, "https://github.com/apple/swift-nio")
        XCTAssertEqual(items[0].version, "2.65.0")
    }

    func testRepositoryURLNormalization() {
        XCTAssertEqual(PackageResolvedParser.normalizeRepositoryURL("https://GitHub.com/Apple/swift-nio.git/"), "https://github.com/Apple/swift-nio")
        XCTAssertEqual(PackageResolvedParser.normalizeRepositoryURL("git@github.com:vapor/vapor.git"), "https://github.com/vapor/vapor")
        XCTAssertEqual(PackageResolvedParser.normalizeRepositoryURL("https://gitlab.com/a/b"), "https://gitlab.com/a/b")
    }

    // MARK: Go

    func testGoModRealCaddy() throws {
        let items = try GoModParser.parse(InventoryFixtures.text("go/go.mod"), context: InventoryFixtures.context("go.mod"))
        // 166 require lines + stdlib.
        XCTAssertEqual(items.count, 167)
        let std = try XCTUnwrap(items.named("stdlib"))
        XCTAssertEqual(std.version, "1.26.0")
        XCTAssertTrue(std.direct)
        let cel = try XCTUnwrap(items.named("cel.dev/cel-go"))
        XCTAssertEqual(cel.version, "v0.32.0")
        XCTAssertTrue(cel.direct)
        XCTAssertEqual(items.filter { !$0.direct }.count, 111, "every `// indirect` line is transitive")
        XCTAssertTrue(items.allSatisfy { $0.ecosystem == .go })
    }

    func testGoModReplaceToolchainAndIndirect() throws {
        let items = try GoModParser.parse(InventoryFixtures.text("go-replace/go.mod"))
        XCTAssertEqual(items.version(of: "stdlib"), "1.22.4", "toolchain wins over the go line")
        XCTAssertEqual(items.version(of: "github.com/gin-gonic/gin"), "v1.9.1")
        let crypto = try XCTUnwrap(items.named("golang.org/x/crypto"))
        XCTAssertFalse(crypto.direct)
        XCTAssertNil(items.named("github.com/old/dep"), "replaced module is gone")
        XCTAssertEqual(items.version(of: "github.com/new/dep"), "v1.2.3")
        XCTAssertNil(items.named("github.com/local/dep"), "local-path replacement drops the module")
        XCTAssertEqual(items.version(of: "github.com/single/line"), "v2.0.0+incompatible")
        XCTAssertNil(items.named("exclude"))
    }

    func testGoModRejectsOtherText() {
        XCTAssertThrowsError(try GoModParser.parse("[package]\nname = \"x\"\n"))
    }

    // MARK: Cargo

    func testCargoLockRealRipgrep() throws {
        let (lock, manifest) = InventoryFixtures.pair("cargo", lockfile: "Cargo.lock", manifest: "Cargo.toml")
        let items = try CargoLockParser.parse(lock, manifest: manifest, context: InventoryFixtures.context("Cargo.lock"))
        // 63 packages, 52 with a registry source (the rest are ripgrep's own crates).
        XCTAssertEqual(items.count, 52)
        XCTAssertEqual(items.version(of: "aho-corasick"), "1.1.5")
        XCTAssertTrue(try XCTUnwrap(items.named("anyhow")).direct)
        XCTAssertTrue(try XCTUnwrap(items.named("bstr")).direct)
        XCTAssertFalse(try XCTUnwrap(items.named("memchr")).direct)
        XCTAssertNil(items.named("grep"), "workspace crates have no source")
        XCTAssertTrue(items.allSatisfy { $0.ecosystem == .crates })
    }

    func testCargoTomlRenamedAndTargetDependencies() {
        let toml = """
        [dependencies]
        serde = "1"
        my-log = { package = "log", version = "0.4" }

        [dependencies.tokio]
        version = "1"

        [target.'cfg(unix)'.dependencies]
        nix = "0.29"

        [dev-dependencies]
        tempfile = "3"
        """
        XCTAssertEqual(ManifestDependencies.cargoToml(toml), ["serde", "log", "tokio", "nix", "tempfile"])
    }

    // MARK: Python

    func testUVLockReal() throws {
        let (lock, manifest) = InventoryFixtures.pair("uv", lockfile: "uv.lock", manifest: "pyproject.toml")
        let items = try UVLockParser.parse(lock, manifest: manifest, context: InventoryFixtures.context("uv.lock"))
        // 50 packages, one of them the project (virtual source).
        XCTAssertEqual(items.count, 49)
        XCTAssertNil(items.named("lab"))
        XCTAssertTrue(try XCTUnwrap(items.named("fastapi")).direct)
        XCTAssertTrue(try XCTUnwrap(items.named("uvicorn")).direct)
        XCTAssertFalse(try XCTUnwrap(items.named("anyio")).direct)
        XCTAssertEqual(items.version(of: "anyio"), "4.14.2")
        XCTAssertTrue(items.allSatisfy { $0.ecosystem == .pypi && $0.name == $0.name.lowercased() })
    }

    func testUVLockDirectFromRequiresDistWithoutManifest() throws {
        let items = try UVLockParser.parse(InventoryFixtures.text("uv/uv.lock"))
        XCTAssertTrue(try XCTUnwrap(items.named("numpy")).direct)
        XCTAssertTrue(try XCTUnwrap(items.named("torch")).direct)
        XCTAssertFalse(try XCTUnwrap(items.named("idna")).direct)
    }

    func testPoetryLockReal() throws {
        let (lock, manifest) = InventoryFixtures.pair("poetry", lockfile: "poetry.lock", manifest: "pyproject.toml")
        let items = try PoetryLockParser.parse(lock, manifest: manifest, context: InventoryFixtures.context("poetry.lock"))
        XCTAssertEqual(items.count, 12)
        XCTAssertEqual(items.version(of: "anyio"), "4.15.1")
        XCTAssertTrue(try XCTUnwrap(items.named("build")).direct)
        XCTAssertTrue(try XCTUnwrap(items.named("cachecontrol")).direct)
        XCTAssertFalse(try XCTUnwrap(items.named("certifi")).direct)
    }

    func testPyprojectNamesNormalized() {
        let names = ManifestDependencies.pyprojectToml(InventoryFixtures.text("poetry/pyproject.toml"))
        XCTAssertTrue(names.contains("poetry-core"))
        XCTAssertTrue(names.contains("cachecontrol"))
        XCTAssertEqual(ManifestDependencies.requirementName("Django[argon2]>=5 ; python_version >= '3.10'"), "django")
        XCTAssertEqual(ManifestDependencies.requirementName("typing_extensions"), "typing-extensions")
    }

    func testRequirementsPinnedOnly() throws {
        let items = try RequirementsParser.parse(InventoryFixtures.text("requirements/requirements.txt"),
                                                 context: InventoryFixtures.context("requirements.txt"))
        XCTAssertEqual(items.names, ["certifi", "charset-normalizer", "django", "idna", "requests", "pyyaml"])
        XCTAssertEqual(items.version(of: "certifi"), "2024.8.30", "hash continuation stripped")
        XCTAssertEqual(items.version(of: "django"), "5.1.2", "extras and marker stripped")
        XCTAssertEqual(items.version(of: "pyyaml"), "6.0.2", "=== is an exact pin too")
        let certifi = try XCTUnwrap(items.named("certifi"))
        XCTAssertFalse(certifi.direct)
        XCTAssertEqual(certifi.depPath, "requests › certifi")
        XCTAssertTrue(try XCTUnwrap(items.named("requests")).direct)
        XCTAssertTrue(try XCTUnwrap(items.named("idna")).direct, "requested by the requirements file as well")
        XCTAssertNil(items.named("urllib3"), "ranges are not pins")
    }

    func testRequirementsRealRequestsDev() throws {
        let items = try RequirementsParser.parse(InventoryFixtures.text("requirements/requirements-dev.txt"))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].name, "pytest-httpbin")
        XCTAssertEqual(items[0].version, "2.1.0")
        XCTAssertTrue(items[0].direct)
    }

    // MARK: Ruby

    func testGemfileLockRealMastodon() throws {
        let (lock, manifest) = InventoryFixtures.pair("ruby", lockfile: "Gemfile.lock", manifest: "Gemfile")
        let items = try GemfileLockParser.parse(lock, manifest: manifest, context: InventoryFixtures.context("Gemfile.lock"))
        // 32 GEM specs + the GIT webpush spec.
        XCTAssertEqual(items.count, 33)
        XCTAssertEqual(items.version(of: "actionpack"), "8.1.4")
        XCTAssertEqual(items.version(of: "webpush"), "1.1.0")
        XCTAssertTrue(try XCTUnwrap(items.named("active_model_serializers")).direct)
        XCTAssertFalse(try XCTUnwrap(items.named("actioncable")).direct)
        XCTAssertTrue(items.allSatisfy { $0.ecosystem == .rubyGems })
    }

    func testGemfileLockPlatformSuffixAndPathSections() throws {
        let lock = """
        PATH
          remote: .
          specs:
            mygem (0.1.0)

        GEM
          remote: https://rubygems.org/
          specs:
            nokogiri (1.16.0-arm64-darwin)
              racc (~> 1.4)
            racc (1.7.3)

        PLATFORMS
          arm64-darwin-23

        DEPENDENCIES
          mygem!
          nokogiri (~> 1.16)

        BUNDLED WITH
           2.5.6
        """
        let items = try GemfileLockParser.parse(lock)
        XCTAssertEqual(items.names, ["nokogiri", "racc"])
        XCTAssertEqual(items.version(of: "nokogiri"), "1.16.0")
        XCTAssertTrue(try XCTUnwrap(items.named("nokogiri")).direct)
        XCTAssertFalse(try XCTUnwrap(items.named("racc")).direct)
    }

    // MARK: Composer

    func testComposerLockReal() throws {
        let (lock, manifest) = InventoryFixtures.pair("composer", lockfile: "composer.lock", manifest: "composer.json")
        let items = try ComposerLockParser.parse(lock, manifest: manifest, context: InventoryFixtures.context("composer.lock"))
        XCTAssertEqual(items.count, 9)
        XCTAssertEqual(items.version(of: "composer/ca-bundle"), "1.6.0")
        XCTAssertTrue(try XCTUnwrap(items.named("composer/ca-bundle")).direct)
        XCTAssertTrue(items.allSatisfy { $0.ecosystem == .packagist && $0.name.contains("/") })
        let direct = ManifestDependencies.composerJSON(manifest!)
        XCTAssertFalse(direct.contains("php"))
        XCTAssertFalse(direct.contains { $0.hasPrefix("ext-") })
    }

    func testComposerSkipsBranchVersions() throws {
        let lock = """
        {"packages": [{"name": "a/b", "version": "dev-main"}, {"name": "c/d", "version": "v2.0.0"}], "packages-dev": []}
        """
        let items = try ComposerLockParser.parse(lock)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].name, "c/d")
    }

    // MARK: kinds

    func testLockfileKindMatching() {
        XCTAssertEqual(LockfileKind.match(fileName: "pnpm-lock.yaml"), .pnpm)
        XCTAssertEqual(LockfileKind.match(fileName: "requirements-dev.txt"), .requirements)
        XCTAssertEqual(LockfileKind.match(fileName: "Dockerfile.prod"), .dockerfile)
        XCTAssertEqual(LockfileKind.match(fileName: "api.Dockerfile"), .dockerfile)
        XCTAssertEqual(LockfileKind.match(fileName: "docker-compose.override.yml"), .compose)
        XCTAssertEqual(LockfileKind.match(fileName: "compose.yaml"), .compose)
        XCTAssertNil(LockfileKind.match(fileName: "package.json"))
        XCTAssertTrue(LockfileKind.isTracked(fileName: "package.json"))
        XCTAssertNil(LockfileKind.match(fileName: "README.md"))
    }
}
