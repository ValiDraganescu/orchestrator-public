import XCTest
@testable import OrchestratorSecurity

/// Nix store paths, Homebrew JSON, and the This Mac / project entry
/// points over fake tools (plus the real ones under `CVE_LIVE=1`).
final class InventoryThisMacTests: XCTestCase {
    // MARK: Nix

    func testNixStorePathRules() {
        func parse(_ p: String) -> String? {
            NixStoreParser.parsePath("/nix/store/5wliazm6jggr4cg2h60kcmmqphb7vwk8-" + p).map { "\($0.pname)|\($0.version)" }
        }
        XCTAssertEqual(parse("openssl-3.6.0"), "openssl|3.6.0")
        XCTAssertEqual(parse("xz-5.8.2"), "xz|5.8.2")
        XCTAssertEqual(parse("perl5.42.3-Digest-HMAC-1.05"), "perl5.42.3-Digest-HMAC|1.05")
        XCTAssertEqual(parse("ncurses-6.6-man"), "ncurses|6.6", "outputs fold into the derivation")
        XCTAssertEqual(parse("brotli-1.2.0-lib"), "brotli|1.2.0")
        XCTAssertEqual(parse("bash-5.3p15"), "bash|5.3p15")
        XCTAssertEqual(parse("python3-3.13.2-env"), "python3|3.13.2")
        XCTAssertEqual(parse("gnupg-2.4.7-21"), "gnupg|2.4.7-21")
        XCTAssertEqual(parse("foo-1.0-rc1"), "foo|1.0-rc1")
        XCTAssertNil(parse("expand-response-params"))
        XCTAssertNil(parse("openssl-3.6.0.drv"))
        XCTAssertNil(parse("source"))
        XCTAssertNil(NixStoreParser.parsePath("/not/a/store/path"))
    }

    func testNixStoreRealProfileClosure() {
        let entries = NixStoreParser.parse(InventoryFixtures.text("nix/nix-store-qR-profile.txt"))
        // 201 store paths; outputs and duplicates fold.
        XCTAssertGreaterThan(entries.count, 120)
        XCTAssertLessThan(entries.count, 201)
        let versions = Dictionary(grouping: entries, by: \.pname).mapValues { $0.map(\.version).sorted() }
        XCTAssertEqual(versions["openssl"], ["3.6.0", "3.6.4"])
        XCTAssertEqual(versions["xz"], ["5.8.2", "5.8.3"])
        XCTAssertEqual(versions["zlib"], ["1.3.1", "1.3.2"])
        XCTAssertEqual(versions["ncurses"], ["6.6"], "man + dev outputs are one entry")
        XCTAssertEqual(versions["git"], ["2.55.0"])
        XCTAssertNil(versions["expand-response-params"])
        XCTAssertFalse(entries.contains { $0.version.hasSuffix("-dev") || $0.version.hasSuffix("-man") })
    }

    func testNixInventoryOverFakeScript() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        InventoryFixtures.writeScript("echo \"$@\" >> \"\(dir)/calls.log\"; cat \"\(InventoryFixtures.url("nix/nix-store-qR-profile.txt").path)\"\n",
                                      to: dir + "/nix-store")
        let profile = dir + "/profile"
        try! FileManager.default.createDirectory(atPath: profile, withIntermediateDirectories: true)
        let runner = ToolRunner(searchPaths: [dir], pathEntries: [], logDirectory: dir + "/logs")
        let nix = NixInventory(runner: runner, roots: [(profile, "nix profile"), (dir + "/missing", "nix system")])
        let out = await nix.collect()
        XCTAssertTrue(out.problems.isEmpty)
        XCTAssertGreaterThan(out.items.count, 120)
        let openssl = out.items.first { $0.name == "openssl" && $0.version == "3.6.0" }
        XCTAssertEqual(openssl?.ecosystem, .nix)
        XCTAssertEqual(openssl?.scope, .thisMac)
        XCTAssertEqual(openssl?.source, "nix profile")
        let log = (try? String(contentsOfFile: dir + "/calls.log", encoding: .utf8)) ?? ""
        XCTAssertEqual(log, "-qR \(profile)\n", "only the existing root is queried, with nix-store -qR")
    }

    func testNixInventoryWithoutNixStoreReportsOnce() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        let runner = ToolRunner(searchPaths: [dir], pathEntries: [], logDirectory: dir + "/logs")
        let out = await NixInventory(runner: runner, roots: [(dir, "nix profile")]).collect()
        XCTAssertTrue(out.items.isEmpty)
        XCTAssertEqual(out.problems.count, 1)
    }

    // MARK: Homebrew

    func testHomebrewInfoParser() throws {
        let items = try HomebrewInfoParser.parse(InventoryFixtures.text("homebrew/brew-info.json"))
        XCTAssertEqual(items.map(\.name), ["openssl@3", "curl", "iterm2"])
        let openssl = items[0]
        XCTAssertEqual(openssl.version, "3.4.0")
        XCTAssertEqual(openssl.ecosystem, .homebrew)
        XCTAssertFalse(openssl.direct, "installed as a dependency")
        XCTAssertTrue(items[1].direct, "installed on request")
        XCTAssertEqual(items[2].version, "3.5.10")
        XCTAssertEqual(items[2].depPath, "cask")
        XCTAssertThrowsError(try HomebrewInfoParser.parse("{\"packages\": []}"))
    }

    func testHomebrewInventoryIsSilentWithoutBrew() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        let brew = HomebrewInventory(runner: ToolRunner(searchPaths: [dir], pathEntries: [], logDirectory: dir + "/logs"))
        XCTAssertFalse(brew.isInstalled)
        let out = await brew.collect()
        XCTAssertTrue(out.items.isEmpty)
        XCTAssertTrue(out.problems.isEmpty)
    }

    func testHomebrewInventoryOverFakeScript() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        InventoryFixtures.writeScript("[ \"$1 $2 $3\" = 'info --json=v2 --installed' ] || exit 9; cat \"\(InventoryFixtures.url("homebrew/brew-info.json").path)\"\n",
                                      to: dir + "/brew")
        let brew = HomebrewInventory(runner: ToolRunner(searchPaths: [dir], pathEntries: [], logDirectory: dir + "/logs"))
        let out = await brew.collect()
        XCTAssertEqual(out.items.count, 3)
        XCTAssertTrue(out.problems.isEmpty)
    }

    // MARK: entry points

    func testThisMacInventoryCombinesSources() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        let fake = FakeDocker.install(in: dir)
        InventoryFixtures.writeScript("cat \"\(InventoryFixtures.url("nix/nix-store-qR-profile.txt").path)\"\n", to: dir + "/nix-store")
        InventoryFixtures.writeScript("cat \"\(InventoryFixtures.url("homebrew/brew-info.json").path)\"\n", to: dir + "/brew")
        var mac = ThisMacInventory(runner: fake.runner)
        mac.nix.roots = [(dir, "nix profile")]
        let result = await mac.collect()
        XCTAssertTrue(result.nixPresent)
        XCTAssertTrue(result.homebrewPresent)
        XCTAssertTrue(result.dockerAnswered)
        XCTAssertEqual(result.localImages.count, 2)
        XCTAssertTrue(result.problems.isEmpty, "\(result.problems)")
        XCTAssertTrue(result.items.allSatisfy { $0.scope == .thisMac })
        let bySource = Dictionary(grouping: result.items, by: \.source)
        XCTAssertGreaterThan(bySource["nix profile"]?.count ?? 0, 100)
        XCTAssertEqual(bySource["homebrew"]?.count, 3)
        let postgres = bySource["docker image postgres:18"] ?? []
        XCTAssertEqual(postgres.first { $0.ecosystem == .dockerImage }?.name, "postgres")
        XCTAssertEqual(postgres.first { $0.name == "util-linux" }?.depPath, "postgres:18 › bsdutils")
        XCTAssertEqual(postgres.first { $0.name == "util-linux" }?.ecosystem, Ecosystem("Debian:13"))
        XCTAssertEqual(bySource["docker image alpine-ssh:latest"]?.first { $0.name == "acl" }?.ecosystem, Ecosystem("Alpine:v3.24"))
    }

    func testThisMacInventorySkipsImagesAlreadyRead() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        let fake = FakeDocker.install(in: dir)
        var mac = ThisMacInventory(runner: fake.runner, skipImages: ["postgres:18"])
        mac.nix.roots = []
        let result = await mac.collect()
        XCTAssertFalse(result.items.contains { $0.source == "docker image postgres:18" })
        XCTAssertTrue(result.items.contains { $0.source == "docker image alpine-ssh:latest" })
    }

    func testThisMacInventoryWithoutDockerSaysSo() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        var mac = ThisMacInventory(runner: ToolRunner(searchPaths: [dir], pathEntries: [], logDirectory: dir + "/logs"))
        mac.nix.roots = []
        let result = await mac.collect()
        XCTAssertFalse(result.dockerAnswered)
        XCTAssertEqual(result.problems.count, 1)
    }

    func testProjectInventoryReadsTheCheckoutsImages() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        let fake = FakeDocker.install(in: dir + "/bin")
        let checkout = dir + "/repo"
        InventoryFixtures.write("FROM postgres:18\nRUN true\n", to: checkout + "/Dockerfile")
        InventoryFixtures.write("services:\n  cache:\n    image: redis:7\n", to: checkout + "/compose.yml")
        InventoryFixtures.write(InventoryFixtures.text("pnpm-v9/pnpm-lock.yaml"), to: checkout + "/pnpm-lock.yaml")
        let projectID = UUID()
        let result = await ProjectInventory.collect(projectID: projectID, checkoutPath: checkout + "/",
                                                    docker: DockerImageReader(runner: fake.runner))
        let scope = InventoryScope.checkout(projectID: projectID, checkoutPath: checkout)
        XCTAssertTrue(result.items.allSatisfy { $0.scope == scope })
        XCTAssertEqual(result.files.map(\.path), ["Dockerfile", "compose.yml", "pnpm-lock.yaml"])
        XCTAssertEqual(result.images.map { "\($0.reference.reference) \($0.read)" }, ["postgres:18 true", "redis:7 false"])
        let bash = result.items.first { $0.name == "bash" && $0.ecosystem == Ecosystem("Debian:13") }
        XCTAssertEqual(bash?.source, "Dockerfile")
        XCTAssertEqual(bash?.depPath, "Dockerfile › FROM postgres:18")
        XCTAssertEqual(result.items.first { $0.name == "util-linux" }?.depPath, "Dockerfile › FROM postgres:18 › bsdutils")
        XCTAssertTrue(result.items.contains { $0.ecosystem == .npm && $0.name == "three" })
        XCTAssertTrue(result.problems.isEmpty, "\(result.problems)")
    }

    func testProjectInventoryWithoutDockerListsReferencesOnly() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        InventoryFixtures.write("FROM node:24-alpine\n", to: dir + "/Dockerfile")
        let result = await ProjectInventory.collect(projectID: UUID(), checkoutPath: dir, docker: nil)
        XCTAssertEqual(result.items.count, 1)
        XCTAssertEqual(result.items[0].ecosystem, .dockerImage)
        XCTAssertEqual(result.images.map(\.read), [false])
    }

    // MARK: live

    func testLiveNixStoreProfile() async throws {
        try XCTSkipUnless(InventoryFixtures.liveEnabled, "set CVE_LIVE=1")
        let out = await NixInventory().collect()
        print("LIVE nix: \(out.items.count) packages, problems: \(out.problems)")
        guard FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.nix-profile") else { throw XCTSkip("no nix profile") }
        XCTAssertFalse(out.items.isEmpty)
        XCTAssertTrue(out.items.contains { $0.name == "openssl" })
    }

    func testLiveThisMacInventory() async throws {
        try XCTSkipUnless(InventoryFixtures.liveEnabled, "set CVE_LIVE=1")
        let result = await ThisMacInventory().collect()
        let bySource = Dictionary(grouping: result.items, by: \.source).mapValues(\.count)
        print("LIVE this mac: nix=\(result.nixPresent) brew=\(result.homebrewPresent) docker=\(result.dockerAnswered) images=\(result.localImages.count)")
        for (source, count) in bySource.sorted(by: { $0.key < $1.key }) { print("LIVE   \(source): \(count)") }
        for p in result.problems { print("LIVE   problem \(p)") }
        XCTAssertFalse(result.items.isEmpty)
    }
}
