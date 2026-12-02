import Foundation

/// Which Orchestrator this process is: the daily driver, the QA sibling, or
/// the Lab (a parallel copy for trying UI changes against real projects).
///
/// Derived from `AppSupportNamespace.name`, so it follows the bundle's
/// `CFBundleName` (`OrchestratorLab.app` → `.lab`) and the test seam alike.
/// Persistence is already isolated by the namespace; this exists for the
/// things the namespace cannot isolate — machine-wide resources a second
/// running copy would fight the daily driver over (global hotkeys, the
/// phone bridge's device identity, project hook files, browser host
/// manifests, auto-fix agents that open pull requests). See
/// `docs/architecture/lab.md`.
public enum AppFlavor: Equatable {
    case production
    case test
    case lab

    /// `CFBundleName`s `AppSupportNamespace` honours.
    static let bundleNames: Set<String> = ["Orchestrator", "OrchestratorTest", "OrchestratorLab"]

    public static var current: AppFlavor { AppFlavor(namespace: AppSupportNamespace.name) }

    /// Every namespace that isn't the daily driver's or the Lab's is a test
    /// one (`OrchestratorTest`, the unit tests' override).
    init(namespace: String) {
        switch namespace {
        case "OrchestratorLab": self = .lab
        case "Orchestrator": self = .production
        default: self = .test
        }
    }

    /// Read once: views check it in `body`, and the bundle never changes.
    public static let isLab: Bool = current == .lab
}
