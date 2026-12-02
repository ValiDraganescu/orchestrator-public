import CoreServices
import Foundation

/// An FSEvents stream over a directory tree, reporting which directories
/// had entries added, removed or renamed (FSEvents' directory-level
/// events, coalesced over `latency`). Delivered on the main queue. Stops
/// when released.
final class DirectoryEventStream {
    /// `directories`: changed folders, no trailing slash. `rescanAll`:
    /// FSEvents dropped events (or the root moved), so every folder may
    /// have changed.
    typealias Handler = (_ directories: Set<String>, _ rescanAll: Bool) -> Void

    private var stream: FSEventStreamRef?
    private let handler: Handler

    init?(path: String, latency: TimeInterval = 0.3, handler: @escaping Handler) {
        self.handler = handler
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<DirectoryEventStream>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            var dirs = Set<String>()
            var rescanAll = false
            let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            for i in 0..<count {
                if flags[i] & rescan != 0 { rescanAll = true }
                if i < list.count {
                    var p = list[i]
                    while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
                    dirs.insert(p)
                }
            }
            me.handler(dirs, rescanAll)
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        ) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
