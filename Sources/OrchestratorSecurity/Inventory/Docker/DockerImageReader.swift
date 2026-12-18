import Foundation

/// One image the local daemon holds (`docker images`).
public struct LocalDockerImage: Hashable, Sendable {
    public var repository: String
    public var tag: String
    public var id: String
    public var digest: String?

    public init(repository: String, tag: String, id: String, digest: String? = nil) {
        self.repository = repository
        self.tag = tag
        self.id = id
        self.digest = digest
    }

    public var reference: ImageReference { ImageReference(repository: repository, tag: tag, digest: digest) }
}

/// The OS database files read out of one image.
public struct DockerImageContents: Sendable {
    public var osRelease: String
    public var dpkgStatus: String?
    public var apkInstalled: String?
    /// RPM distros: the packages in the image's rpm database.
    public var rpmPackages: [RPMPackage]?
}

/// Reads images without running them: `docker create` → `docker cp` of
/// the OS database files (a tar stream on stdout) → `docker rm`. Every
/// command goes through `ToolRunner` (spec §8b, §14).
public struct DockerImageReader: Sendable {
    public var runner: ToolRunner
    /// How long the daemon may take to answer the probe.
    public var probeTimeout: TimeInterval = 5
    public var commandTimeout: TimeInterval = 90

    public init(runner: ToolRunner = ToolRunner()) {
        self.runner = runner
    }

    public var executable: String? { runner.locate("docker") }

    /// `docker version` answers within `probeTimeout`: the daemon is up.
    public func daemonAnswers() async -> Bool {
        guard let docker = executable else { return false }
        guard let out = try? await runner.run(docker, ["version", "--format", "{{.Server.Version}}"],
                                              label: "docker-version", timeout: probeTimeout) else { return false }
        return out.ok && !out.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `docker images --format '{{json .}}'`, dangling (`<none>`) ones left out.
    public func listImages() async throws -> [LocalDockerImage] {
        guard let docker = executable else { throw LockfileParseError("docker is not installed") }
        let out = try await runner.run(docker, ["images", "--format", "{{json .}}", "--no-trunc"], label: "docker-images", timeout: commandTimeout)
        guard out.ok else { throw LockfileParseError("docker images failed: \(out.logTail)") }
        return Self.parseImagesJSON(out.text)
    }

    static func parseImagesJSON(_ text: String) -> [LocalDockerImage] {
        var out: [LocalDockerImage] = []
        for line in text.split(separator: "\n") {
            guard let obj = try? JSONText.object(String(line)) else { continue }
            guard let repo = obj["Repository"] as? String, let tag = obj["Tag"] as? String, let id = obj["ID"] as? String else { continue }
            if repo == "<none>" || tag == "<none>" { continue }
            var digest = obj["Digest"] as? String
            if digest == "<none>" || digest?.isEmpty == true { digest = nil }
            out.append(LocalDockerImage(repository: repo, tag: tag, id: id, digest: digest))
        }
        return out
    }

    /// Reads `/etc/os-release` (following the usual symlink), then the
    /// dpkg, apk or rpm database that distro uses.
    public func read(_ image: ImageReference) async throws -> DockerImageContents {
        guard let docker = executable else { throw LockfileParseError("docker is not installed") }
        let create = try await runner.run(docker, ["create", image.reference], label: "docker-create", timeout: commandTimeout)
        guard create.ok else { throw LockfileParseError("docker create \(image.reference) failed: \(create.logTail)") }
        let containerID = create.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !containerID.isEmpty else { throw LockfileParseError("docker create printed no container id") }
        defer {
            let rmArgs = ["rm", "-f", containerID]
            let r = runner
            Task.detached { _ = try? await r.run(docker, rmArgs, label: "docker-rm", timeout: 60) }
        }
        var osReleaseText = try await copyFile(docker, containerID, "/etc/os-release")
        if osReleaseText == nil { osReleaseText = try await copyFile(docker, containerID, "/usr/lib/os-release") }
        guard let osRelease = osReleaseText else {
            throw LockfileParseError("\(image.reference) has no /etc/os-release")
        }
        var contents = DockerImageContents(osRelease: osRelease)
        switch OSReleaseParser.ecosystem(osRelease) {
        case .distro(let eco) where eco.family == "Alpine":
            contents.apkInstalled = try await copyFile(docker, containerID, "/lib/apk/db/installed")
        case .distro(let eco) where eco.versionScheme == .rpm:
            if let database = try await copyRPMDatabase(docker, containerID) {
                contents.rpmPackages = try database.packages()
            }
        case .distro:
            contents.dpkgStatus = try await copyFile(docker, containerID, "/var/lib/dpkg/status")
        case .unsupported:
            break
        }
        return contents
    }

    /// rpm keeps its database in sqlite since 4.16 (RHEL 9, Amazon Linux
    /// 2023), at either path, with a WAL that may hold the last install;
    /// Berkeley DB `Packages` before that (RHEL 8, Amazon Linux 2).
    func copyRPMDatabase(_ docker: String, _ containerID: String) async throws -> RPMDatabase? {
        for dir in ["/var/lib/rpm", "/usr/lib/sysimage/rpm"] {
            if let main = try await copyData(docker, containerID, "\(dir)/rpmdb.sqlite") {
                return .sqlite(main: main, wal: try await copyData(docker, containerID, "\(dir)/rpmdb.sqlite-wal"))
            }
        }
        return try await copyData(docker, containerID, "/var/lib/rpm/Packages").map(RPMDatabase.berkeley)
    }

    /// `docker cp -L <id>:<path> -` → the file's text, nil when it doesn't
    /// exist in the image.
    func copyFile(_ docker: String, _ containerID: String, _ path: String) async throws -> String? {
        try await copyData(docker, containerID, path).map { String(decoding: $0, as: UTF8.self) }
    }

    func copyData(_ docker: String, _ containerID: String, _ path: String) async throws -> Data? {
        let out = try await runner.run(docker, ["cp", "-L", "\(containerID):\(path)", "-"], label: "docker-cp", timeout: commandTimeout, probe: true)
        guard out.ok else { return nil }
        return TarReader.firstRegularFile(in: out.stdout)?.contents
    }
}
