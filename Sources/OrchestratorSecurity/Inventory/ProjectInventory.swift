import Foundation

/// Everything one checkout contributes: the lockfile scan, plus the OS
/// packages of every image its Dockerfiles and compose files name that is
/// present locally (`docker images`), read without running it.
public struct ProjectInventoryResult: Sendable {
    public var items: [InventoryItem]
    public var files: [ScannedFile]
    public var problems: [InventoryProblem]
    /// Image references the checkout names, with whether each was read.
    public var images: [(reference: ImageReference, source: String, read: Bool)]
}

public enum ProjectInventory {
    /// `docker`: nil skips image reading (the references are still listed).
    /// `localImages`: the daemon's images when already listed by the
    /// caller (This Mac does it once per run); nil lists them here.
    /// `lockfiles`: the lockfile scan when the caller already has it (the
    /// main branch's, read from a commit); nil scans the checkout's disk.
    public static func collect(projectID: UUID, checkoutPath: String,
                               docker: DockerImageReader? = DockerImageReader(),
                               localImages: [LocalDockerImage]? = nil,
                               lockfiles: LockfileScanResult? = nil) async -> ProjectInventoryResult {
        let scan: LockfileScanResult
        if let lockfiles {
            scan = lockfiles
        } else {
            scan = await LockfileScanner.scan(checkoutPath: checkoutPath, projectID: projectID)
        }
        let root = LockfileScanner.normalized(checkoutPath)
        let scope = InventoryScope.checkout(projectID: projectID, checkoutPath: root)
        var result = ProjectInventoryResult(items: scan.items, files: scan.files, problems: scan.problems, images: [])

        let imageItems = scan.items.filter { $0.ecosystem == .dockerImage }
        guard !imageItems.isEmpty else { return result }

        var images: [LocalDockerImage] = localImages ?? []
        var daemonUp = localImages != nil
        if localImages == nil, let docker, await docker.daemonAnswers() {
            daemonUp = true
            do { images = try await docker.listImages() } catch {
                result.problems.append(InventoryProblem(source: "docker", message: "\(error)"))
            }
        }

        var readRefs = Set<String>()
        for item in imageItems {
            let ref = ImageReference(repository: item.name, tag: item.version)
            let local = images.first { $0.repository == ref.repository && $0.tag == ref.tag }
            guard let docker, daemonUp, let local, readRefs.insert(ref.reference + "|" + item.source).inserted else {
                result.images.append((ref, item.source, false))
                continue
            }
            do {
                let contents = try await docker.read(local.reference)
                let context = ParseContext(scope: scope, source: item.source)
                let prefix = [(item.source as NSString).lastPathComponent, item.depPath ?? "FROM \(ref.reference)"]
                let (items, problem) = ImageOSInventory.items(osRelease: contents.osRelease, dpkgStatus: contents.dpkgStatus,
                                                              apkInstalled: contents.apkInstalled, rpmPackages: contents.rpmPackages, context: context, pathPrefix: prefix)
                result.items += items
                if let problem { result.problems.append(InventoryProblem(source: "\(item.source) › \(ref.reference)", message: problem.message)) }
                result.images.append((ref, item.source, true))
            } catch {
                result.problems.append(InventoryProblem(source: "\(item.source) › \(ref.reference)", message: "\(error)"))
                result.images.append((ref, item.source, false))
            }
        }
        return result
    }
}
