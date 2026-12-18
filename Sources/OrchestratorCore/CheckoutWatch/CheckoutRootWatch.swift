import CoreServices
import Foundation

/// One checkout's watch, shared by its subscribers (`CheckoutWatcher`).
/// All of its state lives on `queue`:
/// - the plan (`WatchPlan`), asked of git again when the spine may have
///   changed: an entry added or removed in a spine folder, a folder made or
///   renamed in a clean one (a first build's `target/`), a `.gitignore`
///   touched, dropped events. At most once every 3 s, a second after the
///   first sign;
/// - one kqueue source per spine folder: its listing is kept, and each
///   change of it is reported as entries created or removed;
/// - one FSEvents stream over the clean folders and the spine files the
///   subscribers want. When those paths change a new stream starts before
///   the old one stops, so nothing falls between them (an event may come
///   twice).
final class CheckoutRootWatch: @unchecked Sendable {
    struct Subscriber {
        let id: UUID
        let interest: WatchInterest
        let queue: DispatchQueue
        let handler: @Sendable (CheckoutChangeBatch) -> Void
    }

    let root: String
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var subscribers: [Subscriber] = []

    // On `queue` only.
    private var plan: WatchPlan?
    private var stopped = false
    private var stream: FSEventStreamRef?
    private var streamPaths: [String] = []
    private var gitStatePaths: Set<String> = []
    private var folderSources: [String: DispatchSourceFileSystemObject] = [:]
    private var listings: [String: [String: Bool]] = [:]
    private var replanItem: DispatchWorkItem?
    private var lastPlanned = Date.distantPast

    static let latency: CFTimeInterval = 0.3
    static let replanDelay: TimeInterval = 1
    static let replanSpacing: TimeInterval = 3

    init(root: String) {
        self.root = root
        queue = DispatchQueue(label: "orchestrator.checkout-watch", qos: .utility)
    }

    func add(_ subscriber: Subscriber) {
        lock.lock()
        subscribers.append(subscriber)
        lock.unlock()
        queue.async { [self] in
            guard !stopped else { return }
            if plan == nil { replanNow() } else { refreshStream() }
        }
    }

    /// Returns true when no subscriber is left (the watcher then stops it).
    func remove(_ id: UUID) -> Bool {
        lock.lock()
        subscribers.removeAll { $0.id == id }
        let empty = subscribers.isEmpty
        lock.unlock()
        if !empty { queue.async { [self] in if !stopped { refreshStream() } } }
        return empty
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            replanItem?.cancel()
            replanItem = nil
            stopStream()
            for source in folderSources.values { source.cancel() }
            folderSources = [:]
            listings = [:]
        }
    }

    // MARK: Plan

    private func scheduleReplan() {
        guard replanItem == nil, !stopped else { return }
        let wait = max(Self.replanDelay, Self.replanSpacing - Date().timeIntervalSince(lastPlanned))
        let item = DispatchWorkItem { [weak self] in self?.replanNow() }
        replanItem = item
        queue.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func replanNow() {
        replanItem = nil
        guard !stopped else { return }
        lastPlanned = Date()
        let new = PerfTrace.measure("watch.plan", warnMs: 1000, detail: root) { WatchPlan.make(root: root) }
        let old = plan
        plan = new
        applyFolderSources(new)
        refreshStream()
        if let old, old != new, new.unignores(from: old) {
            deliver([], rescan: true, gitState: false)
        }
    }

    // MARK: Spine folders (kqueue)

    private func applyFolderSources(_ plan: WatchPlan) {
        let wanted = Set(plan.absoluteSpineFolders)
        for (path, source) in folderSources where !wanted.contains(path) {
            source.cancel()
            folderSources[path] = nil
            listings[path] = nil
        }
        for path in wanted where folderSources[path] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue
            )
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source else { return }
                self.folderChanged(path, events: source.data)
            }
            source.setCancelHandler { close(fd) }
            folderSources[path] = source
            listings[path] = Self.listing(of: path)
            source.resume()
        }
    }

    private func folderChanged(_ path: String, events: DispatchSource.FileSystemEvent) {
        guard !stopped else { return }
        if events.contains(.delete) || events.contains(.rename) {
            scheduleReplan()
        }
        guard events.contains(.write) else { return }
        let old = listings[path] ?? [:]
        let new = Self.listing(of: path)
        listings[path] = new
        var changes: [CheckoutChange] = []
        for (name, isFolder) in new where old[name] != isFolder {
            if let wasFolder = old[name] {
                changes.append(CheckoutChange(path: path + "/" + name, kind: .removed, isDirectory: wasFolder, entriesChanged: true))
            }
            changes.append(CheckoutChange(path: path + "/" + name, kind: .created, isDirectory: isFolder, entriesChanged: true))
        }
        for (name, wasFolder) in old where new[name] == nil {
            changes.append(CheckoutChange(path: path + "/" + name, kind: .removed, isDirectory: wasFolder, entriesChanged: true))
        }
        guard !changes.isEmpty else { return }
        // A new entry may be a folder to watch whole, a file to follow, or
        // a new ignored folder: the plan says which.
        scheduleReplan()
        deliver(changes, rescan: false, gitState: false)
    }

    /// Name → is a folder, for one folder's entries.
    static func listing(of path: String) -> [String: Bool] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return [:] }
        var out: [String: Bool] = [:]
        for name in names { out[name] = WatchPlan.isFolder(path + "/" + name) }
        return out
    }

    // MARK: Stream (FSEvents)

    private func wantedPaths(_ plan: WatchPlan) -> (paths: [String], gitState: [String]) {
        lock.lock()
        let interests = subscribers.map(\.interest)
        lock.unlock()
        var paths = plan.cleanFolders
        if !plan.spineFiles.isEmpty, interests.contains(where: { if case .none = $0.spineFiles { return false }; return true }) {
            paths += plan.spineFiles.filter { file in
                let name = (file as NSString).lastPathComponent
                return interests.contains { $0.wants(fileNamed: name) }
            }
        }
        let gitState = interests.contains(where: \.gitState) ? plan.gitStateFiles : []
        return (paths + gitState, gitState)
    }

    private func refreshStream() {
        guard let plan, !stopped else { return }
        let wanted = wantedPaths(plan)
        gitStatePaths = Set(wanted.gitState)
        guard wanted.paths != streamPaths || stream == nil else { return }
        let old = stream
        stream = nil
        streamPaths = wanted.paths
        if !wanted.paths.isEmpty {
            stream = startStream(paths: wanted.paths, watchRoot: !plan.isRepo)
        }
        Log.info("checkout-watch \(root): \(plan.isRepo ? "" : "no repo, whole root; ")\(plan.cleanFolders.count) clean folders, "
                 + "\(wanted.paths.count - plan.cleanFolders.count) files, \(folderSources.count) spine folders (kqueue), "
                 + "\(plan.ignored.count) ignored left out")
        if let old { teardown(old) }
    }

    private func startStream(paths: [String], watchRoot: Bool) -> FSEventStreamRef? {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<CheckoutRootWatch>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            me.streamEvents(list, flags: Array(UnsafeBufferPointer(start: flags, count: min(count, list.count))))
        }
        var flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
        if watchRoot { flags |= kFSEventStreamCreateFlagWatchRoot }
        guard let created = FSEventStreamCreate(
            nil, callback, &context, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), Self.latency, FSEventStreamCreateFlags(flags)
        ) else {
            Unmanaged.passUnretained(self).release()
            return nil
        }
        FSEventStreamSetDispatchQueue(created, queue)
        PerfTrace.measure("watch.stream.start", warnMs: 500, detail: "\(paths.count) paths \(root)") {
            _ = FSEventStreamStart(created)
        }
        return created
    }

    private func stopStream() {
        guard let stream else { return }
        self.stream = nil
        streamPaths = []
        teardown(stream)
    }

    /// Stops a stream and drops the reference its context holds (every
    /// stream's context is `self`, retained by `startStream`). On `queue`,
    /// where the stream's cancel callout runs.
    private func teardown(_ stream: FSEventStreamRef) {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        Unmanaged.passUnretained(self).release()
    }

    private func streamEvents(_ paths: [String], flags: [FSEventStreamEventFlags]) {
        guard !stopped else { return }
        let mustScan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
        let item = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemIsDir
                                           | kFSEventStreamEventFlagItemIsSymlink | kFSEventStreamEventFlagItemIsHardlink)
        let isDir = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
        let created = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)
        let modified = FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)
        let entries = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                                              | kFSEventStreamEventFlagItemRenamed)
        var changes: [CheckoutChange] = []
        var rescan = false
        var gitState = false
        var replan = false
        for (path, flag) in zip(paths, flags) {
            if flag & mustScan != 0 { rescan = true; replan = true; continue }
            if gitStatePaths.contains(path) { gitState = true; continue }
            guard flag & item != 0 else { continue }
            let folder = flag & isDir != 0
            if (folder && flag & entries != 0) || (path as NSString).lastPathComponent == ".gitignore" { replan = true }
            var info = stat()
            let kind: CheckoutChange.Kind
            if lstat(path, &info) != 0 {
                kind = .removed
            } else if flag & created != 0, flag & modified == 0 {
                kind = .created
            } else {
                kind = .modified
            }
            changes.append(CheckoutChange(path: path, kind: kind, isDirectory: folder, entriesChanged: flag & entries != 0))
        }
        if replan { scheduleReplan() }
        deliver(changes, rescan: rescan, gitState: gitState)
    }

    // MARK: Delivery

    private func deliver(_ changes: [CheckoutChange], rescan: Bool, gitState: Bool) {
        lock.lock()
        let targets = subscribers
        lock.unlock()
        for subscriber in targets {
            let batch = CheckoutChangeBatch(changes: changes, rescan: rescan,
                                            gitState: gitState && subscriber.interest.gitState)
            guard !batch.changes.isEmpty || batch.rescan || batch.gitState else { continue }
            let handler = subscriber.handler
            subscriber.queue.async { handler(batch) }
        }
    }
}
