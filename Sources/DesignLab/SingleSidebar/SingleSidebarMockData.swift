import SwiftUI
import OrchestratorUI

/// One checkout of a mock project: the main checkout or a linked
/// `git worktree`. Mirrors what the real picker would list from
/// `git worktree list` plus the worktree colors in `RootProject`.
struct MockWorktree: Identifiable, Hashable {
    let id: String
    let name: String
    let branch: String
    let path: String
    /// Worktree tint; nil for the main checkout (it is never tinted).
    let color: Color?
    var isMain: Bool { color == nil }

    static func main(_ path: String, branch: String = "main") -> MockWorktree {
        MockWorktree(id: "main", name: "main checkout", branch: branch, path: path, color: nil)
    }
}

/// Same four states as `OrchestratorCore.AgentActivity`.
enum MockActivity: Hashable {
    case none, working, finished
    case needsInput(String)

    var needsInput: Bool {
        if case .needsInput = self { return true }
        return false
    }
}

struct MockAgent: Identifiable, Hashable {
    let id: String
    let name: String
    var worktreeID: String = "main"
    /// Set on the agent the worktree was spawned with, so it leads the group.
    var forkedFrom: String? = nil
    var activity: MockActivity = .none
    var unread: Int = 0
    var running: Bool = true
}

/// What the Team section shows: every checkout (today's behavior) or one.
enum WorktreeScope: Hashable {
    case all
    case worktree(String)
}

/// A project as the project picker lists it, with everything its
/// sidebar shows.
struct MockProjectEntry: Identifiable {
    let id: String
    let name: String
    let path: String
    let letter: String
    let color: Color
    /// Claude profile chip ("personal", "bookings"); nil = default.
    var profile: String? = nil
    var terminals: [String] = []
    var worktrees: [MockWorktree] = []
    var agents: [MockAgent] = []

    var waiting: Int { agents.filter(\.activity.needsInput).count }
    var unread: Int { agents.reduce(0) { $0 + $1.unread } }

    func worktree(_ id: String) -> MockWorktree? { worktrees.first { $0.id == id } }
    func agents(in worktreeID: String) -> [MockAgent] { agents.filter { $0.worktreeID == worktreeID } }
    func waiting(in worktreeID: String) -> Int { agents(in: worktreeID).filter(\.activity.needsInput).count }

    /// Waiting agents the current scope hides.
    func hiddenWaiting(outside scope: WorktreeScope) -> Int {
        guard case .worktree(let id) = scope else { return 0 }
        return agents.filter { $0.worktreeID != id && $0.activity.needsInput }.count
    }
}

enum SingleSidebarMock {
    static let projects: [MockProjectEntry] = [
        simple("shopfront", "~/git/dev/shopfront", "B", .green, profile: "personal",
               agents: [MockAgent(id: "bz-api", name: "api", activity: .finished)]),
        bookings,
        simple("autocraft", "~/git/dev/autocraft", "A", .brown, profile: "personal",
               agents: [MockAgent(id: "ac-build", name: "builds", activity: .needsInput("Asked you a question"), unread: 1),
                        MockAgent(id: "ac-ue", name: "unreal-cursors", activity: .working)]),
        simple("local-ai", "~/git/dev/local-ai", "L", .pink, profile: "personal"),
        orchestrator,
        simple("bookings-migration", "~/git/acme/bookings-migration", "T", .red, profile: "bookings",
               agents: [MockAgent(id: "tm-1", name: "schema-diff", activity: .finished, unread: 3)]),
        simple("architect", "~/git/dev/architect", "A", .green),
        simple("fleet-tracker", "~/git/fleet/fleet-tracker", "M", .red),
        simple("assistant", "~/git/assistant", "A", .purple, profile: "personal"),
        simple("run-is-fun", "~/git/dev/run-is-fun", "R", .indigo),
        simple("fleet-driver", "~/git/fleet/fleet-driver", "M", .green),
        simple("harborv2", "~/git/harbor/harborv2", "T", .red),
        simple("harbor", "~/git/harbor", "T", .teal),
        simple("northwind", "~/git/northwind", "N", .teal),
        simple("mein-land", "~/git/dev/goal-test", "M", .purple, profile: "personal"),
        simple("inkwell", "~/git/dev/inkwell", "A", .green),
        simple("teaching-games", "~/git/dev/teaching-games", "T", .green),
    ]

    static let bookings = MockProjectEntry(
        id: "bookings_api",
        name: "bookings_api",
        path: "~/git/acme/bookings_api",
        letter: "T", color: Color(red: 0.70, green: 0.22, blue: 0.20),
        profile: "bookings",
        terminals: ["bookings_api-2"],
        worktrees: [
            .main("~/git/acme/bookings_api"),
            MockWorktree(id: "navigation", name: "navigation", branch: "worktree/wt-19f03544",
                         path: "…-worktrees/navigation", color: .blue),
            MockWorktree(id: "payments", name: "payments-refactor", branch: "worktree/payments-refactor",
                         path: "…-worktrees/payments-refactor", color: .purple),
            MockWorktree(id: "hotfix", name: "hotfix-login", branch: "worktree/hotfix-login",
                         path: "…-worktrees/hotfix-login", color: .orange),
        ],
        agents: [
            MockAgent(id: "design-system", name: "design-system", activity: .finished),
            MockAgent(id: "sequoia-design", name: "sequoia-design", activity: .working),
            MockAgent(id: "abloy-research", name: "abloy-research", activity: .needsInput("Asked you a question"), unread: 1),
            MockAgent(id: "gaucho", name: "Gaucho"),
            MockAgent(id: "rwg", name: "RwG testing", running: false),
            MockAgent(id: "qa-research", name: "qa-research", activity: .finished),
            MockAgent(id: "navigation", name: "navigation", worktreeID: "navigation", forkedFrom: "main", activity: .working),
            MockAgent(id: "nav-tests", name: "nav-tests", worktreeID: "navigation", activity: .needsInput("Plan ready for review")),
            MockAgent(id: "nav-review", name: "nav-review", worktreeID: "navigation", activity: .finished),
            MockAgent(id: "payments", name: "payments", worktreeID: "payments", forkedFrom: "main", activity: .finished, unread: 2),
            MockAgent(id: "payments-qa", name: "payments-qa", worktreeID: "payments", activity: .working),
            // `hotfix-login` has no agents: exercises the empty Team state.
        ]
    )

    static let orchestrator = MockProjectEntry(
        id: "orchestrator",
        name: "orchestrator",
        path: "~/git/dev/orchestrator",
        letter: "O", color: Color(red: 0.20, green: 0.50, blue: 0.55),
        profile: "personal",
        terminals: ["orchestrator-2"],
        worktrees: [
            .main("~/git/dev/orchestrator", branch: "dev"),
            MockWorktree(id: "sidebar", name: "single-sidebar", branch: "worktree/single-sidebar",
                         path: "…-worktrees/single-sidebar", color: .teal),
        ],
        agents: [
            MockAgent(id: "o-main", name: "orchestrator", activity: .working),
            MockAgent(id: "o-notes", name: "notes", activity: .finished),
            MockAgent(id: "o-sb", name: "single-sidebar", worktreeID: "sidebar", forkedFrom: "dev",
                      activity: .needsInput("Waiting for permission")),
        ]
    )

    private static func simple(_ name: String, _ path: String, _ letter: String, _ color: Color,
                               profile: String? = nil, agents: [MockAgent] = []) -> MockProjectEntry {
        MockProjectEntry(id: name, name: name, path: path, letter: letter, color: color.opacity(0.85),
                         profile: profile, terminals: [name], worktrees: [.main(path)], agents: agents)
    }
}

/// Mock-side swatch: main checkout = house, worktree = branch, nil = all.
struct WorktreeSwatch: View {
    let worktree: MockWorktree?
    var size: CGFloat = 18

    var body: some View {
        let symbol = worktree.map { $0.isMain ? "house.fill" : "arrow.triangle.branch" } ?? "square.stack.3d.up"
        ScopeSwatch(color: worktree?.color, symbol: symbol, size: size)
    }
}
