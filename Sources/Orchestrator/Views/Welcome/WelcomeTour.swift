import AppKit
import OrchestratorCore
import SwiftUI

/// Which window shows the welcome tour. One at a time, app-wide.
@MainActor
final class WelcomeTour: ObservableObject {
    static let shared = WelcomeTour()

    /// The window (its `AppState`) the tour's sheet is on, nil when closed.
    @Published private(set) var window: ObjectIdentifier?

    /// First launch: the first window shows the tour once. An install that
    /// already has projects is not a first launch; it is marked as seen.
    func showOnFirstLaunch(in state: AppState, hasProjects: Bool) {
        guard !FeatureSettings.tourSeen, window == nil else { return }
        if hasProjects {
            FeatureSettings.tourSeen = true
        } else {
            window = ObjectIdentifier(state)
        }
    }

    /// Help ▸ Welcome to Orchestrator, Settings ▸ Features.
    func show() {
        guard let state = WindowStates.shared.active else { return }
        NSApp.activate(ignoringOtherApps: true)
        WindowStates.shared.window(for: state)?.makeKeyAndOrderFront(nil)
        window = ObjectIdentifier(state)
    }

    func close() {
        FeatureSettings.tourSeen = true
        window = nil
    }
}

/// The tour's pictures: `Contents/Resources/Welcome` of the app bundle
/// (`Resources/Welcome` in the repo, copied by `make app`).
enum WelcomeArt {
    private static var cache: [String: NSImage] = [:]

    @MainActor
    static func image(_ name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Welcome") else { return nil }
        for ext in ["jpg", "png"] {
            let url = folder.appendingPathComponent("\(name).\(ext)")
            if let image = NSImage(contentsOf: url) {
                cache[name] = image
                return image
            }
        }
        return nil
    }
}
