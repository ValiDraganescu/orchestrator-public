import Foundation

/// The applications on this Mac, for the launcher. A scan of the usual
/// folders (not Spotlight: an app has to be found even while the index is
/// being rebuilt). Read off main; `current` answers at once from the last scan.
public final class LauncherApps: @unchecked Sendable {
    public static let shared = LauncherApps()

    public struct App: Sendable, Hashable {
        public let name: String
        public let path: String
        /// `name` folded for matching.
        public let folded: String
    }

    private let lock = NSLock()
    private var apps: [App] = []
    private var scanning = false
    private let queue = DispatchQueue(label: "launcher.apps", qos: .userInitiated)

    public var current: [App] {
        lock.lock(); defer { lock.unlock() }
        return apps
    }

    /// Scans again in the background; `done` runs on main when the list changed.
    public func refresh(done: (@MainActor @Sendable () -> Void)? = nil) {
        lock.lock()
        if scanning { lock.unlock(); return }
        scanning = true
        lock.unlock()
        queue.async {
            let found = Self.scan()
            self.lock.lock()
            let changed = found != self.apps
            self.apps = found
            self.scanning = false
            self.lock.unlock()
            if changed, let done { Task { @MainActor in done() } }
        }
    }

    static func folders() -> [String] {
        let home = NSHomeDirectory()
        return [
            "/Applications", "/Applications/Utilities", "\(home)/Applications",
            "/System/Applications", "/System/Applications/Utilities",
            "/System/Library/CoreServices/Applications", "/System/Library/CoreServices",
        ]
    }

    static func scan() -> [App] {
        let fm = FileManager.default
        var seen = Set<String>()
        var out: [App] = []
        func add(_ path: String) {
            guard seen.insert(path).inserted else { return }
            var name = fm.displayName(atPath: path)
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
            out.append(App(name: name, path: path, folded: LauncherMatch.fold(name)))
        }
        for folder in folders() {
            guard let entries = try? fm.contentsOfDirectory(atPath: folder) else { continue }
            // CoreServices holds hundreds of helpers: only the ones people open.
            let coreServices = folder == "/System/Library/CoreServices"
            for entry in entries where !entry.hasPrefix(".") {
                let path = "\(folder)/\(entry)"
                if entry.hasSuffix(".app") {
                    if coreServices, !["Finder.app", "Siri.app"].contains(entry) { continue }
                    add(path)
                } else if !coreServices, folder == "/Applications" || folder.hasSuffix("/Applications"), !folder.hasPrefix("/System") {
                    // One level down: "Adobe Acrobat DC/Adobe Acrobat.app".
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                          let inner = try? fm.contentsOfDirectory(atPath: path) else { continue }
                    for app in inner where app.hasSuffix(".app") { add("\(path)/\(app)") }
                }
            }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
