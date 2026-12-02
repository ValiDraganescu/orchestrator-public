import Foundation

extension Bundle {
    /// This module's bundled resources (the docs template, the page server's
    /// web files, the project tree runner).
    ///
    /// In the app they are copied to `Contents/Resources` (`make app`) and
    /// read from there. `Bundle.module` alone looks beside the executable's
    /// bundle and then at the build folder's absolute path, which exists only
    /// on the Mac that built the app: anywhere else it traps.
    static let docsResources: Bundle = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Orchestrator_OrchestratorProjectDocs.bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return .module
    }()
}
