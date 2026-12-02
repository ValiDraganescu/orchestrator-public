import SwiftUI

@main
struct DesignLabApp: App {
    @StateObject private var state = DesignLabState()

    var body: some Scene {
        WindowGroup("Orchestrator Design Lab") {
            DesignLabContentView()
                .environmentObject(state)
                .preferredColorScheme(.dark)
                .frame(minWidth: 900, minHeight: 600)
        }
        // Hides the AppKit window title (and the seam between the
        // sidebar-column / content halves of the title bar). Traffic
        // lights stay; toolbar items remain in the unified title-bar
        // strip. The in-app tabs strip becomes the de-facto top chrome.
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
    }
}
