import AppKit
import SwiftUI

// PROTOTYPE — throwaway. `swift run TreemapPrototype [root]`; root defaults to cwd.
let rootPath = CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath
let root = URL(fileURLWithPath: (rootPath as NSString).expandingTildeInPath).standardizedFileURL
let t0 = Date()
let tree = Scanner.scan(root: root)
print("scanned \(tree.fileCount) files, \(tree.lines) lines in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900),
                      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
window.title = "Treemap prototype — \(root.lastPathComponent)"
window.contentView = NSHostingView(rootView: PrototypeRoot(tree: tree))
window.isReleasedWhenClosed = false
window.center()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()
