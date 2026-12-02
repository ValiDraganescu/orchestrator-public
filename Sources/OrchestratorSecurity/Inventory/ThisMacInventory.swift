import Foundation

/// The `This Mac` scope (spec §8b): the Nix profile(s), Homebrew when
/// installed, and every local Docker image's OS packages.
public struct ThisMacInventoryResult: Sendable {
    public var items: [InventoryItem]
    public var problems: [InventoryProblem]
    /// What was reachable, for the scope's header.
    public var nixPresent: Bool
    public var homebrewPresent: Bool
    public var dockerAnswered: Bool
    /// The daemon's images (reused by `ProjectInventory` callers).
    public var localImages: [LocalDockerImage]
}

public struct ThisMacInventory: Sendable {
    public var nix: NixInventory
    public var homebrew: HomebrewInventory
    public var docker: DockerImageReader?
    /// Images already read for a project in this run are skipped (`repo:tag`).
    public var skipImages: Set<String>

    public init(runner: ToolRunner = ToolRunner(), docker: DockerImageReader? = nil, skipImages: Set<String> = []) {
        self.nix = NixInventory(runner: runner)
        self.homebrew = HomebrewInventory(runner: runner)
        self.docker = docker ?? DockerImageReader(runner: runner)
        self.skipImages = skipImages
    }

    public func collect() async -> ThisMacInventoryResult {
        var result = ThisMacInventoryResult(items: [], problems: [], nixPresent: false, homebrewPresent: false,
                                            dockerAnswered: false, localImages: [])
        let nixOut = await nix.collect()
        result.nixPresent = !nixOut.items.isEmpty || !nixOut.problems.isEmpty
        result.items += nixOut.items
        result.problems += nixOut.problems

        result.homebrewPresent = homebrew.isInstalled
        let brewOut = await homebrew.collect()
        result.items += brewOut.items
        result.problems += brewOut.problems

        guard let docker, docker.executable != nil else {
            result.problems.append(InventoryProblem(source: "docker", message: "Docker is not installed"))
            return result
        }
        guard await docker.daemonAnswers() else {
            result.problems.append(InventoryProblem(source: "docker", message: "the Docker daemon did not answer"))
            return result
        }
        result.dockerAnswered = true
        do {
            result.localImages = try await docker.listImages()
        } catch {
            result.problems.append(InventoryProblem(source: "docker", message: "\(error)"))
            return result
        }
        for image in result.localImages {
            let ref = image.reference
            let label = "\(image.repository):\(image.tag)"
            guard !skipImages.contains(label) else { continue }
            let source = "docker image \(label)"
            result.items.append(ImageReference(repository: image.repository, tag: image.tag, digest: image.digest, origin: label)
                .item(context: ParseContext(scope: .thisMac, source: source)))
            do {
                let contents = try await docker.read(ref)
                let (items, problem) = ImageOSInventory.items(osRelease: contents.osRelease, dpkgStatus: contents.dpkgStatus,
                                                              apkInstalled: contents.apkInstalled, rpmPackages: contents.rpmPackages,
                                                              context: ParseContext(scope: .thisMac, source: source), pathPrefix: [label])
                result.items += items
                if let problem { result.problems.append(problem) }
            } catch {
                result.problems.append(InventoryProblem(source: source, message: "\(error)"))
            }
        }
        return result
    }
}
