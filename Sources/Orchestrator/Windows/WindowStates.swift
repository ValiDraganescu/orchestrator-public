import AppKit

/// Every open Orchestrator window's `AppState`, for the app-wide code
/// that isn't inside a window's view tree: agent notifications (is the
/// agent on screen in any window, which window should reveal it) and the
/// input-lag context line. Menu commands use `@FocusedObject` instead.
///
/// Each window owns its own `AppState` (`OrchestratorWindow`), so two
/// windows can show different projects. Entries are weak: a closed
/// window's state drops out on its own.
@MainActor
final class WindowStates {
    static let shared = WindowStates()

    private struct Entry {
        weak var state: AppState?
        weak var window: NSWindow?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    /// The window that was key most recently.
    private weak var lastActive: AppState?

    func register(_ state: AppState) {
        prune()
        if entries[ObjectIdentifier(state)] == nil {
            entries[ObjectIdentifier(state)] = Entry(state: state, window: nil)
        }
        if lastActive == nil { lastActive = state }
    }

    func attach(_ window: NSWindow?, to state: AppState) {
        entries[ObjectIdentifier(state)] = Entry(state: state, window: window)
    }

    func becameActive(_ state: AppState) {
        lastActive = state
    }

    /// Live window states, most recently active first.
    var all: [AppState] {
        prune()
        let states = entries.values.compactMap(\.state)
        guard let lastActive else { return states }
        return [lastActive] + states.filter { $0 !== lastActive }
    }

    /// The window state menus and notifications act on.
    var active: AppState? { all.first }

    func window(for state: AppState) -> NSWindow? {
        entries[ObjectIdentifier(state)]?.window
    }

    private func prune() {
        entries = entries.filter { $0.value.state != nil }
    }
}
