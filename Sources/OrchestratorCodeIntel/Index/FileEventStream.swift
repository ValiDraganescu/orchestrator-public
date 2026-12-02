import CoreServices
import Foundation

/// File-level FSEvents over a worktree: which files were created, changed,
/// removed or renamed, coalesced over `latency`, delivered on the main
/// queue. `rescan` = FSEvents dropped events and anything may have changed.
final class FileEventStream {
    struct Change: Hashable {
        enum Kind: Int { case created = 1, changed = 2, deleted = 3 }
        let path: String
        let kind: Kind
    }

    typealias Handler = (_ changes: [Change], _ rescan: Bool) -> Void

    private var stream: FSEventStreamRef?
    private let handler: Handler

    init?(path: String, latency: TimeInterval = 0.5, handler: @escaping Handler) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<FileEventStream>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            var changes: [Change] = []
            var rescan = false
            let mustScan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            for i in 0..<min(count, list.count) {
                let flag = flags[i]
                if flag & mustScan != 0 { rescan = true; continue }
                guard flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0 else { continue }
                let path = list[i]
                let exists = FileManager.default.fileExists(atPath: path)
                let kind: Change.Kind
                if !exists {
                    kind = .deleted
                } else if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated) != 0,
                          flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified) == 0 {
                    kind = .created
                } else {
                    kind = .changed
                }
                changes.append(Change(path: path, kind: kind))
            }
            me.handler(changes, rescan)
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                                     | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer)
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
