import AppKit
import Foundation

/// Catalog of "Open In <editor>" entries shown under a project's context
/// menu. Resolved against `NSWorkspace` at menu-open time so newly-installed
/// editors appear without an app restart.
///
/// Lives in `OrchestratorCore` so any app target's sidebar can share a
/// single source of truth.
public enum OpenInEditors {
    public struct Entry {
        public let name: String
        public let bundleID: String
        public let appURL: URL
    }

    private static let catalog: [(name: String, bundleID: String)] = [
        ("Visual Studio Code", "com.microsoft.VSCode"),
        ("VS Code Insiders", "com.microsoft.VSCodeInsiders"),
        ("Cursor", "com.todesktop.230313mzl4w4u92"),
        ("Windsurf", "com.exafunction.windsurf"),
        ("Zed", "dev.zed.Zed"),
        ("Sublime Text", "com.sublimetext.4"),
        ("IntelliJ IDEA", "com.jetbrains.intellij"),
        ("IntelliJ IDEA CE", "com.jetbrains.intellij.ce"),
        ("PyCharm", "com.jetbrains.pycharm"),
        ("PyCharm CE", "com.jetbrains.pycharm.ce"),
        ("WebStorm", "com.jetbrains.WebStorm"),
        ("GoLand", "com.jetbrains.goland"),
        ("RubyMine", "com.jetbrains.rubymine"),
        ("CLion", "com.jetbrains.CLion"),
        ("PhpStorm", "com.jetbrains.PhpStorm"),
        ("Rider", "com.jetbrains.rider"),
        ("AppCode", "com.jetbrains.AppCode"),
        ("DataGrip", "com.jetbrains.datagrip"),
        ("Android Studio", "com.google.android.studio"),
        ("Xcode", "com.apple.dt.Xcode"),
        ("Nova", "com.panic.Nova"),
        ("BBEdit", "com.barebones.bbedit"),
        ("TextMate", "com.macromates.TextMate"),
        ("Fleet", "com.jetbrains.fleet"),
    ]

    public static func installed() -> [Entry] {
        catalog.compactMap { item -> Entry? in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID) else {
                return nil
            }
            return Entry(name: item.name, bundleID: item.bundleID, appURL: url)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Open `path` in the user's default app (Finder for directories).
    public static func openInFinder(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// The terminal app "New Native Terminal Here" opens: the first
    /// installed third-party terminal that opens a window at a folder handed
    /// to it, else Terminal.app (always present).
    public static func nativeTerminal() -> Entry? {
        let terminals = [
            ("Ghostty", "com.mitchellh.ghostty"),
            ("iTerm", "com.googlecode.iterm2"),
            ("Warp", "dev.warp.Warp-Stable"),
            ("Terminal", "com.apple.Terminal"),
        ]
        for (name, bundleID) in terminals {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return Entry(name: name, bundleID: bundleID, appURL: url)
            }
        }
        return nil
    }

    /// Open a new window of the native terminal with its shell in `path`.
    public static func openNativeTerminal(at path: String) {
        guard let terminal = nativeTerminal() else { return }
        open(path: path, with: terminal)
    }

    /// Open `path` with a specific editor app.
    public static func open(path: String, with entry: Entry) {
        NSWorkspace.shared.open(
            [URL(fileURLWithPath: path)],
            withApplicationAt: entry.appURL,
            configuration: NSWorkspace.OpenConfiguration()
        )
    }
}
