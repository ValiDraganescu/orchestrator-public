import AppKit
import SwiftUI

/// Hides the window's sidebar toggle while the current tab has no sidebar
/// (Audio, Pull Requests, Servers, Assistant): the shared
/// split view stays mounted under them, so SwiftUI keeps its toggle in the
/// title bar, where it toggled an invisible sidebar.
///
/// It hides the AppKit toolbar item rather than removing it: SwiftUI adds
/// the toggle only when it first builds the toolbar and never re-adds a
/// removed one (ADR 0009 lists `.toolbar(removing:)` among the fixes that
/// don't work).
struct SidebarToggleVisibility: NSViewRepresentable {
    let hidden: Bool

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.hidesToggle = hidden
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.hidesToggle = hidden
    }

    final class ProbeView: NSView {
        var hidesToggle = false {
            didSet { if hidesToggle != oldValue { applySoon() } }
        }
        private var observer: NSObjectProtocol?

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            applySoon()
            // SwiftUI rebuilds the toolbar's items when the tabs' toolbar
            // content changes, and a rebuilt toggle comes in unhidden.
            if let toolbar = window?.toolbar {
                observer = NotificationCenter.default.addObserver(forName: NSToolbar.willAddItemNotification, object: toolbar, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.applySoon() }
                }
            }
        }

        /// Now, and again after the update in progress has rebuilt the
        /// toolbar (the tab switch that changed `hidesToggle` also changes
        /// its items).
        private func applySoon() {
            apply()
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        private func apply() {
            guard let toolbar = window?.toolbar else { return }
            for item in toolbar.items where Self.isSidebarToggle(item) {
                if item.isHidden != hidesToggle { item.isHidden = hidesToggle }
            }
        }

        /// AppKit's own identifier, or SwiftUI's item that sends
        /// `toggleSidebar:`.
        private static func isSidebarToggle(_ item: NSToolbarItem) -> Bool {
            if item.itemIdentifier == .toggleSidebar { return true }
            if item.action == #selector(NSSplitViewController.toggleSidebar(_:)) { return true }
            return item.itemIdentifier.rawValue.localizedCaseInsensitiveContains("toggleSidebar")
                || item.itemIdentifier.rawValue.localizedCaseInsensitiveContains("sidebarToggle")
        }
    }
}
