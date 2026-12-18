import CoreServices
import Foundation

/// FSEvents on one folder, debounced: `handler` runs on the watcher's queue
/// once the folder has been quiet for `debounce` seconds.
///
/// `start` and `stop` only queue the work: starting and stopping a stream
/// are synchronous calls to `fseventsd`, which take seconds when it is
/// busy, and `ProjectDocsStore` calls them on main. A queued block holds
/// the watcher, so it outlives its stream. Knowledge: `fsevents-calls-block-main`.
final class DocsFolderWatcher: @unchecked Sendable {
    private let folder: URL
    private let debounce: TimeInterval
    private let handler: @Sendable () -> Void
    private let queue = DispatchQueue(label: "orchestrator.project-docs.watcher", qos: .utility)
    // Touched on `queue` only.
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?

    init(folder: URL, debounce: TimeInterval, handler: @escaping @Sendable () -> Void) {
        self.folder = folder
        self.debounce = debounce
        self.handler = handler
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    func start() {
        queue.async { [self] in
            guard stream == nil else { return }
            var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                               retain: nil, release: nil, copyDescription: nil)
            let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
                guard let info else { return }
                Unmanaged<DocsFolderWatcher>.fromOpaque(info).takeUnretainedValue().schedule()
            }
            let root = folder.resolvingSymlinksInPath().path
            guard let created = FSEventStreamCreate(
                nil, callback, &context, [root] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
                FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagWatchRoot)
            ) else { return }
            stream = created
            FSEventStreamSetDispatchQueue(created, queue)
            FSEventStreamStart(created)
        }
    }

    func stop() {
        queue.async { [self] in
            pending?.cancel()
            pending = nil
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    /// On `queue` (the stream's callback).
    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            self.handler()
        }
        pending = item
        queue.asyncAfter(deadline: .now() + debounce, execute: item)
    }
}
