import XCTest
@testable import OrchestratorSecurity

/// Dockerfile / compose parsing, the image OS databases, the tar reader,
/// and `DockerImageReader` over a fake `docker` script (plus the real
/// daemon under `CVE_LIVE=1`).
final class InventoryDockerTests: XCTestCase {
    // MARK: Dockerfile

    func testDockerfileRealMultiStageWithArgDefault() throws {
        let images = try DockerfileParser.parse(InventoryFixtures.text("docker/Dockerfile.visit"))
        // Three stages, all from the same resolved base.
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(images[0].repository, "node")
        XCTAssertEqual(images[0].tag, "24-alpine")
        XCTAssertEqual(images[0].origin, "FROM node:24-alpine")
    }

    func testDockerfileRealStageChain() throws {
        let images = try DockerfileParser.parse(InventoryFixtures.text("docker/Dockerfile.integrations"))
        XCTAssertEqual(images.map(\.reference), ["node:24.21.0-slim"], "every stage builds on the one slim base")
    }

    func testDockerfileHandMadeShapes() throws {
        let images = try DockerfileParser.parse(InventoryFixtures.text("docker/Dockerfile.stages"))
        XCTAssertEqual(images.map(\.reference), [
            "python:3.12-slim",
            "ghcr.io/acme/runtime:1.4@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            "localhost:5000/internal/tool:latest",
        ])
        XCTAssertEqual(images[0].platform, "$BUILDPLATFORM", "a build-time variable with no ARG default stays as written")
        XCTAssertEqual(images[1].tag, "1.4")
        XCTAssertNotNil(images[1].digest)
        // `FROM builder AS test` and `FROM scratch` add nothing; the heredoc FROM is skipped;
        // `${UNDEFINED_ARG}` is unresolved and dropped.
        XCTAssertFalse(images.contains { $0.repository == "not-an-image" })
    }

    func testDockerfileWithoutFromIsAnError() {
        XCTAssertThrowsError(try DockerfileParser.parse("RUN echo hi\n"))
    }

    func testDockerfileSubstitution() {
        let args = ["V": "24", "EMPTY": ""]
        XCTAssertEqual(DockerfileParser.substitute("node:${V}-alpine", args: args), "node:24-alpine")
        XCTAssertEqual(DockerfileParser.substitute("node:$V", args: args), "node:24")
        XCTAssertEqual(DockerfileParser.substitute("${X:-fallback}", args: args), "fallback")
        XCTAssertEqual(DockerfileParser.substitute("${EMPTY:-fallback}", args: args), "fallback")
        XCTAssertEqual(DockerfileParser.substitute("${X}", args: args), "${X}")
    }

    func testImageItemCarriesOrigin() {
        let item = ImageReference.parse("postgres:18", origin: "FROM postgres:18")!.item(context: InventoryFixtures.context("Dockerfile"))
        XCTAssertEqual(item.ecosystem, .dockerImage)
        XCTAssertEqual(item.name, "postgres")
        XCTAssertEqual(item.version, "18")
        XCTAssertEqual(item.depPath, "FROM postgres:18")
        XCTAssertTrue(item.direct)
    }

    func testImageReferenceParsing() {
        XCTAssertEqual(ImageReference.parse("postgres")?.reference, "postgres:latest")
        XCTAssertEqual(ImageReference.parse("localhost:5000/x")?.repository, "localhost:5000/x")
        XCTAssertEqual(ImageReference.parse("localhost:5000/x")?.tag, "latest")
        XCTAssertEqual(ImageReference.parse("a/b:1@sha256:ff")?.digest, "sha256:ff")
        XCTAssertEqual(ImageReference.parse("a/b:1@sha256:ff")?.reference, "a/b:1@sha256:ff")
        XCTAssertEqual(ImageReference.parse("a/b@sha256:ff")?.reference, "a/b@sha256:ff")
        XCTAssertNil(ImageReference.parse("${IMG}"))
    }

    // MARK: compose

    func testComposeRealFiles() throws {
        let visit = try ComposeFileParser.parse(InventoryFixtures.text("docker/docker-compose.visit.yml"))
        XCTAssertEqual(visit.compactMap { $0.image?.reference }, ["postgis/postgis:16-3.4-alpine", "minio/minio:latest", "minio/mc:latest"])
        let integrations = try ComposeFileParser.parse(InventoryFixtures.text("docker/docker-compose.integrations.yml"))
        XCTAssertEqual(integrations.count, 1)
        XCTAssertNil(integrations[0].image, "a built service's image: is what it produces")
        XCTAssertEqual(integrations[0].buildDockerfile, "Dockerfile")
    }

    func testComposeHandMadeShapes() throws {
        let services = try ComposeFileParser.parse(InventoryFixtures.text("docker/compose.yaml"))
        let byName = Dictionary(uniqueKeysWithValues: services.map { ($0.name, $0) })
        XCTAssertEqual(byName["api"]?.buildDockerfile, "services/api/Dockerfile.prod")
        XCTAssertEqual(byName["worker"]?.buildDockerfile, "services/worker/Dockerfile")
        XCTAssertEqual(byName["db"]?.image?.reference, "postgres:16.4")
        XCTAssertEqual(byName["cache"]?.image?.reference, "valkey/valkey:8-alpine", "${VAR:-default} takes the default")
        XCTAssertNil(byName["broken"]?.image, "an unresolved variable is not an image")
        XCTAssertEqual(byName["registry"]?.image?.repository, "localhost:5000/acme/thing")
        XCTAssertEqual(byName["registry"]?.image?.tag, "2.0")
        XCTAssertThrowsError(try ComposeFileParser.parse("version: '3'\n"))
    }

    // MARK: os-release / dpkg / apk

    func testOSReleaseEcosystems() {
        XCTAssertEqual(OSReleaseParser.ecosystem(InventoryFixtures.text("docker/os-release-debian13.txt")), .distro(Ecosystem("Debian:13")))
        XCTAssertEqual(OSReleaseParser.ecosystem(InventoryFixtures.text("docker/os-release-alpine3.24.txt")), .distro(Ecosystem("Alpine:v3.24")))
        XCTAssertEqual(OSReleaseParser.ecosystem(InventoryFixtures.text("docker/os-release-amzn2023.txt")), .distro(Ecosystem("Amazon Linux:2023")))
        XCTAssertEqual(OSReleaseParser.ecosystem(InventoryFixtures.text("docker/os-release-ubi9.txt")), .distro(Ecosystem("Red Hat:enterprise_linux:9")))
        XCTAssertEqual(OSReleaseParser.ecosystem(InventoryFixtures.text("docker/os-release-ubi8.txt")), .distro(Ecosystem("Red Hat:enterprise_linux:8")))
        XCTAssertEqual(OSReleaseParser.ecosystem("ID=\"rocky\"\nVERSION_ID=\"9.5\"\n"), .distro(Ecosystem("Rocky Linux:9")))
        XCTAssertEqual(OSReleaseParser.ecosystem("ID=\"almalinux\"\nVERSION_ID=\"8.10\"\n"), .distro(Ecosystem("AlmaLinux:8")))
        XCTAssertEqual(OSReleaseParser.ecosystem("ID=fedora\nVERSION_ID=42\nPRETTY_NAME=\"Fedora Linux 42\"\n"),
                       .unsupported(id: "fedora", prettyName: "Fedora Linux 42"))
        let ubuntu = "NAME=\"Ubuntu\"\nVERSION_ID=\"24.04\"\nVERSION=\"24.04.1 LTS (Noble Numbat)\"\nID=ubuntu\n"
        XCTAssertEqual(OSReleaseParser.ecosystem(ubuntu), .distro(Ecosystem("Ubuntu:24.04:LTS")))
        XCTAssertEqual(OSReleaseParser.ecosystem("ID=ubuntu\nVERSION_ID=\"25.04\"\nVERSION=\"25.04 (Plucky Puffin)\"\n"), .distro(Ecosystem("Ubuntu:25.04")))
    }

    func testDpkgStatusUsesSourcePackage() {
        let entries = DpkgStatusParser.parse(InventoryFixtures.text("docker/dpkg-status-postgres18.txt"))
        XCTAssertEqual(entries.count, 40, "all 40 paragraphs are installed")
        let bash = entries.first { $0.binary == "bash" }!
        XCTAssertEqual(bash.source, "bash")
        XCTAssertEqual(bash.version, "5.2.37-2", "the source version, not the binNMU +b10")
        let bsdutils = entries.first { $0.binary == "bsdutils" }!
        XCTAssertEqual(bsdutils.source, "util-linux")
        XCTAssertEqual(bsdutils.version, "2.41.5-0+deb13u1")
        let gnupg = entries.first { $0.binary == "gnupg" }!
        XCTAssertEqual(gnupg.source, "gnupg2")
        XCTAssertEqual(gnupg.version, "2.4.7-21+deb13u1", "a Source: without a version keeps the binary version")
        let notInstalled = "Package: ghost\nStatus: deinstall ok config-files\nVersion: 1\n\n"
        XCTAssertTrue(DpkgStatusParser.parse(notInstalled).isEmpty)
    }

    func testApkInstalledUsesOrigin() {
        let entries = ApkInstalledParser.parse(InventoryFixtures.text("docker/apk-installed-openssh.txt"))
        XCTAssertEqual(entries.count, 20)
        let libs = entries.first { $0.package == "acl-libs" }!
        XCTAssertEqual(libs.origin, "acl")
        XCTAssertEqual(libs.version, "2.3.2-r1")
        XCTAssertEqual(entries.filter { $0.origin == "coreutils" }.count, 4)
    }

    func testImageOSInventoryItemsAndNotScanned() {
        let ctx = InventoryFixtures.context("Dockerfile")
        let debian = ImageOSInventory.items(osRelease: InventoryFixtures.text("docker/os-release-debian13.txt"),
                                            dpkgStatus: InventoryFixtures.text("docker/dpkg-status-postgres18.txt"), apkInstalled: nil,
                                            context: ctx, pathPrefix: ["Dockerfile", "FROM postgres:18"])
        XCTAssertNil(debian.problem)
        let bsdutils = debian.items.first { $0.depPath?.hasSuffix("bsdutils") == true }!
        XCTAssertEqual(bsdutils.name, "util-linux")
        XCTAssertEqual(bsdutils.ecosystem, Ecosystem("Debian:13"))
        XCTAssertEqual(bsdutils.depPath, "Dockerfile › FROM postgres:18 › bsdutils")
        XCTAssertEqual(debian.items.first { $0.name == "bash" }?.depPath, "Dockerfile › FROM postgres:18")
        XCTAssertEqual(debian.items.filter { $0.name == "gnupg2" }.count, 1, "one source version, many binaries")

        let alpine = ImageOSInventory.items(osRelease: InventoryFixtures.text("docker/os-release-alpine3.24.txt"), dpkgStatus: nil,
                                            apkInstalled: InventoryFixtures.text("docker/apk-installed-openssh.txt"),
                                            context: ctx, pathPrefix: ["openssh:latest"])
        XCTAssertEqual(alpine.items.first { $0.name == "coreutils" }?.ecosystem, Ecosystem("Alpine:v3.24"))
        XCTAssertEqual(alpine.items.filter { $0.name == "coreutils" }.count, 1)

        let fedora = ImageOSInventory.items(osRelease: "ID=fedora\nVERSION_ID=42\nPRETTY_NAME=\"Fedora Linux 42\"\n", dpkgStatus: nil,
                                            apkInstalled: nil, context: ctx, pathPrefix: [])
        XCTAssertTrue(fedora.items.isEmpty)
        XCTAssertTrue(fedora.problem?.message.hasPrefix("not scanned") == true)
        let amznWithoutDB = ImageOSInventory.items(osRelease: InventoryFixtures.text("docker/os-release-amzn2023.txt"), dpkgStatus: nil,
                                                   apkInstalled: nil, context: ctx, pathPrefix: [])
        XCTAssertNotNil(amznWithoutDB.problem)
    }

    // MARK: tar

    func testTarReaderExtractsTheFile() throws {
        let dir = InventoryFixtures.temporaryDirectory(self)
        InventoryFixtures.write("ID=alpine\nVERSION_ID=3.20.1\n", to: dir + "/os-release")
        let tarPath = dir + "/out.tar"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-cf", tarPath, "-C", dir, "os-release"]
        p.environment = ProcessInfo.processInfo.environment.merging(["COPYFILE_DISABLE": "1"]) { $1 }
        try p.run()
        p.waitUntilExit()
        let file = try XCTUnwrap(TarReader.firstRegularFile(in: Data(contentsOf: URL(fileURLWithPath: tarPath))))
        XCTAssertEqual(file.name, "os-release")
        XCTAssertEqual(String(decoding: file.contents, as: UTF8.self), "ID=alpine\nVERSION_ID=3.20.1\n")
        XCTAssertNil(TarReader.firstRegularFile(in: Data(count: 1024)))
    }

    func testDockerImagesJSONLines() {
        let text = """
        {"Containers":"0","Digest":"\\u003cnone\\u003e","ID":"e269d90c2f23","Repository":"localhost:5055/app-staging","Tag":"tree-abc"}
        {"Digest":"sha256:640c","ID":"640c5e62cea0","Repository":"valkey/valkey","Tag":"8"}
        {"Digest":"<none>","ID":"x","Repository":"<none>","Tag":"<none>"}
        """
        let images = DockerImageReader.parseImagesJSON(text)
        XCTAssertEqual(images.count, 2)
        XCTAssertNil(images[0].digest)
        XCTAssertEqual(images[1].digest, "sha256:640c")
        XCTAssertEqual(images[1].reference.reference, "valkey/valkey:8@sha256:640c")
    }

    // MARK: fake docker through LoggedProcess

    func testDockerImageReaderOverFakeScript() async throws {
        let fake = FakeDocker.install(in: InventoryFixtures.temporaryDirectory(self))
        let reader = DockerImageReader(runner: fake.runner)
        XCTAssertNotNil(reader.executable)
        let answers = await reader.daemonAnswers()
        XCTAssertTrue(answers)
        let images = try await reader.listImages()
        XCTAssertEqual(images.map(\.repository), ["postgres", "alpine-ssh"])

        let debian = try await reader.read(ImageReference(repository: "postgres", tag: "18"))
        XCTAssertTrue(debian.osRelease.contains("Debian"))
        XCTAssertNotNil(debian.dpkgStatus)
        XCTAssertNil(debian.apkInstalled)

        let alpine = try await reader.read(ImageReference(repository: "alpine-ssh", tag: "latest"))
        XCTAssertNotNil(alpine.apkInstalled)
        XCTAssertNil(alpine.dpkgStatus)

        try await Task.sleep(nanoseconds: 300_000_000)   // the deferred `docker rm` is detached
        let log = (try? String(contentsOfFile: fake.logPath, encoding: .utf8)) ?? ""
        XCTAssertTrue(log.contains("create postgres:18"), log)
        XCTAssertTrue(log.contains("cp -L container123:/etc/os-release -"), log)
        XCTAssertTrue(log.contains("cp -L container123:/var/lib/dpkg/status -"), log)
        XCTAssertTrue(log.contains("cp -L container123:/lib/apk/db/installed -"), log)
        XCTAssertTrue(log.contains("rm -f container123"), log)
        XCTAssertFalse(log.split(separator: "\n").contains { $0.hasPrefix("run ") || $0.hasPrefix("start ") || $0.hasPrefix("container run ") || $0.hasPrefix("container start ") }, "images are never started")
    }

    func testDockerProbeFailsWhenDaemonIsDown() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        InventoryFixtures.writeScript("echo 'Cannot connect to the Docker daemon' >&2; exit 1\n", to: dir + "/docker")
        let reader = DockerImageReader(runner: ToolRunner(searchPaths: [dir], pathEntries: [], logDirectory: dir + "/logs"))
        let answers = await reader.daemonAnswers()
        XCTAssertFalse(answers)
    }

    func testDockerProbeTimesOut() async {
        let dir = InventoryFixtures.temporaryDirectory(self)
        InventoryFixtures.writeScript("sleep 30\n", to: dir + "/docker")
        var reader = DockerImageReader(runner: ToolRunner(searchPaths: [dir], pathEntries: [], logDirectory: dir + "/logs"))
        reader.probeTimeout = 0.5
        let answers = await reader.daemonAnswers()
        XCTAssertFalse(answers)
    }

    // MARK: live

    func testLiveDockerReadsALocalImage() async throws {
        try XCTSkipUnless(InventoryFixtures.liveEnabled, "set CVE_LIVE=1 to run against the real daemon")
        let reader = DockerImageReader()
        guard await reader.daemonAnswers() else { throw XCTSkip("docker daemon not answering") }
        let images = try await reader.listImages()
        guard let image = images.first(where: { $0.repository == "postgres" }) ?? images.first else { throw XCTSkip("no local images") }
        let contents = try await reader.read(image.reference)
        let result = ImageOSInventory.items(osRelease: contents.osRelease, dpkgStatus: contents.dpkgStatus,
                                            apkInstalled: contents.apkInstalled,
                                            context: ParseContext(scope: .thisMac, source: "docker image \(image.repository):\(image.tag)"),
                                            pathPrefix: ["\(image.repository):\(image.tag)"])
        print("LIVE docker \(image.repository):\(image.tag): \(result.items.count) packages, problem: \(result.problem?.message ?? "none")")
        XCTAssertTrue(!result.items.isEmpty || result.problem != nil)
    }
}

/// A `docker` stand-in: answers `version`, `images`, `create`, `cp -L … -`
/// (a real tar stream of the matching fixture) and `rm`, logging every
/// call. The created image decides Debian or Alpine fixtures.
struct FakeDocker {
    var runner: ToolRunner
    var logPath: String

    static func install(in dir: String) -> FakeDocker {
        let fixtures = InventoryFixtures.url("docker").path
        let log = dir + "/calls.log"
        let state = dir + "/image"
        let script = """
        echo "$@" >> "\(log)"
        case "$1" in
          version) echo "29.6.1";;
          images)
            echo '{"Repository":"postgres","Tag":"18","ID":"sha256:aaa","Digest":"<none>"}'
            echo '{"Repository":"<none>","Tag":"<none>","ID":"sha256:000","Digest":"<none>"}'
            echo '{"Repository":"alpine-ssh","Tag":"latest","ID":"sha256:bbb","Digest":"sha256:ccc"}';;
          create) echo "$2" > "\(state)"; echo container123;;
          cp)
            path="${3#*:}"
            img=$(cat "\(state)")
            case "$img" in *alpine*) os=os-release-alpine3.24.txt;; *) os=os-release-debian13.txt;; esac
            case "$path" in
              /etc/os-release) f="$os";;
              /var/lib/dpkg/status) f=dpkg-status-postgres18.txt; case "$img" in *alpine*) exit 1;; esac;;
              /lib/apk/db/installed) f=apk-installed-openssh.txt; case "$img" in *alpine*) ;; *) exit 1;; esac;;
              *) echo "no such file" >&2; exit 1;;
            esac
            t=$(mktemp -d); cp "\(fixtures)/$f" "$t/$(basename "$path")"; /usr/bin/tar -cf - -C "$t" "$(basename "$path")"; rm -rf "$t";;
          rm) echo "$3";;
          *) echo "unexpected: $@" >&2; exit 2;;
        esac
        """
        InventoryFixtures.writeScript(script, to: dir + "/docker")
        let runner = ToolRunner(searchPaths: [dir], pathEntries: [], logDirectory: dir + "/logs")
        return FakeDocker(runner: runner, logPath: log)
    }
}
