import AppKit
import Foundation
import OrchestratorCore
import OrchestratorSecurity

extension SecurityActions {
    /// The live actions: each forwards to `SecurityStore`, from an event
    /// path, and routes a throw or a refusal into `ui.errorMessage`. Fix /
    /// Mitigate reveal the agent the store spawned through the window's
    /// `AppState` select path (Projects tab, the project, the session; the
    /// worktree scope follows the agent).
    @MainActor
    static func make(store: SecurityStore, terminals: TerminalStore, state: AppState) -> SecurityActions {
        let ui = state.security
        var a = SecurityActions()
        a.syncNow = { Task { await store.syncNow() } }
        a.rescan = { projectID in
            Task {
                if let projectID {
                    // The store keeps the button busy for at least a moment;
                    // the toast says what the scan read and found.
                    if let summary = await store.rescanProject(projectID: projectID) {
                        ui.toast = "Rescanned \(summary.text)"
                    }
                } else {
                    await store.rescanThisMac()
                    ui.toast = "Rescanned This Mac"
                }
            }
        }
        a.fixWithAgent = { findingID in
            Task {
                do {
                    let session = try await store.startFix(findingID: findingID)
                    Self.reveal(session: session, terminals: terminals, state: state)
                } catch {
                    ui.errorMessage = "Fix with agent: \(error.localizedDescription)"
                }
            }
        }
        a.mitigateWithAgent = { findingID in
            Task {
                do {
                    let session = try await store.startMitigate(findingID: findingID)
                    Self.reveal(session: session, terminals: terminals, state: state)
                } catch {
                    ui.errorMessage = "Mitigate with agent: \(error.localizedDescription)"
                }
            }
        }
        a.openAgent = { session in Self.reveal(session: session, terminals: terminals, state: state) }
        a.copyForAgent = { finding, branch in
            Task {
                let brief = await store.agentBrief(finding: finding, branchFinding: branch)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(brief, forType: .string)
                ui.toast = "Brief for \(finding.cveID ?? finding.vulnID) copied: paste it to your agent"
            }
        }
        a.sendToAgent = { finding, session, branch in
            Task {
                let brief = await store.agentBrief(finding: finding, branchFinding: branch)
                guard let projectID = finding.scope.projectID,
                      SecurityBranchAgents.send(brief, type: "task", to: session, projectID: projectID) else {
                    ui.errorMessage = "Send to agent: that terminal is gone"
                    return
                }
                ui.toast = "Sent \(finding.cveID ?? finding.vulnID) to \(terminals.findSession(session)?.displayTitle ?? "the agent")"
            }
        }
        a.openURL = { url in NSWorkspace.shared.open(url) }
        a.openInProject = { findingID, projectID in
            SecurityReveal.reveal(findingID: findingID, projectID: projectID, in: state, terminals: terminals)
        }
        a.fieldReport = { cveID, refresh in
            Self.requestReport(cveID: cveID, force: refresh, store: store, ui: ui, state: state)
        }
        a.ignore = { target in state.securityIgnoreTarget = target }
        a.unignore = { findingID in Task { await store.unignore(findingID: findingID) } }
        a.addWatchlistTerm = { term in Task { await store.addWatchlistTerm(term) } }
        a.removeWatchlistTerm = { term in Task { await store.removeWatchlistTerm(term) } }
        a.copyUpgrade = { projectID, packages in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(store.upgradeBrief(projectID: projectID, packages: packages), forType: .string)
            ui.toast = packages.count == 1
                ? "Upgrade brief for \(packages[0].name) copied: paste it to your agent"
                : "Upgrade brief for \(packages.count) packages copied: paste it to your agent"
        }
        a.upgradeWithAgent = { projectID, packages in
            Task {
                do {
                    let session = try await store.startUpgrade(projectID: projectID, packages: packages)
                    Self.reveal(session: session, terminals: terminals, state: state)
                } catch {
                    ui.errorMessage = "Upgrade with agent: \(error.localizedDescription)"
                }
            }
        }
        a.checkReleases = { projectID, checkout in
            Task {
                await store.checkReleases(projectID: projectID, mainCheckout: checkout)
                ui.toast = "Checked the package registries"
            }
        }
        return a
    }

    /// `requestFieldReport`: over budget and not forced, the hoisted prompt
    /// asks first (its Run button calls back with `force: true`).
    @MainActor
    static func requestReport(cveID: String, force: Bool, store: SecurityStore, ui: SecurityTabUIState, state: AppState) {
        ui.reportsRequested.insert(cveID)
        Task {
            let outcome = await store.requestFieldReport(cveID: cveID, force: force)
            ui.reportsRequested.remove(cveID)
            switch outcome {
            case .ran: break
            case .overBudget(let budget):
                state.securityBudgetPrompt = SecurityBudgetPrompt(cveID: cveID, spentTodayUSD: budget.spentTodayUSD,
                                                                 dailyUSD: budget.dailyUSD, estimateUSD: budget.estimateUSD)
            case .failed(let message):
                ui.errorMessage = "Field report for \(cveID): \(message)"
            }
        }
    }

    /// Show the agent's terminal: its project, Projects tab, the session
    /// (which moves the worktree scope to the agent's checkout).
    @MainActor
    static func reveal(session: UUID, terminals: TerminalStore, state: AppState) {
        guard let terminal = terminals.findSession(session) else { return }
        if let root = terminals.roots.first(where: { root in root.claudeAgents.contains { $0.id == terminal.id } }) {
            state.selectRoot(root.id, store: terminals)
        }
        state.currentTab = .projects
        state.selectTerminalSession(session)
    }
}

/// Landing on a finding: Project ▸ Library ▸ Security with it selected, or
/// the Security tab's This Mac scope. `SecurityWiring.revealFinding`
/// (notification clicks) goes through `revealFromAnywhere`.
@MainActor
enum SecurityReveal {
    static func reveal(findingID: String, projectID: UUID?, in state: AppState, terminals: TerminalStore) {
        guard let projectID, let root = terminals.findRoot(projectID) else {
            state.currentTab = .security
            state.security.scope = .thisMac
            return
        }
        state.selectRoot(root.id, store: terminals)
        state.currentTab = .projects
        state.selectLibraryItem(.security(projectPath: root.cwd))
        let workspace = state.workspace(for: root)
        workspace.securityMode = .findings
        workspace.selectedSecurityFindingID = findingID
        workspace.expandedSecurityReportID = findingID
    }

    /// A branch notification: the project's Security page with that
    /// checkout as the worktree scope, so its "This worktree" card leads.
    /// `brief` (the notification's Copy action) goes to the clipboard.
    static func revealBranchFromAnywhere(checkout: String, projectID: UUID?, brief: String?, terminals: TerminalStore) {
        if let brief {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(brief, forType: .string)
        }
        let states = WindowStates.shared.all
        guard let projectID, let root = terminals.findRoot(projectID),
              let target = states.first(where: { $0.selectedRootID == projectID }) ?? states.first else { return }
        target.selectRoot(root.id, store: terminals)
        target.currentTab = .projects
        target.selectLibraryItem(.security(projectPath: root.cwd))
        target.selectWorktreeScope(checkout == root.cwd ? .main : .worktree(path: checkout))
        target.workspace(for: root).securityMode = .findings
        if brief != nil { target.security.toast = "Brief copied: paste it to your agent" }
        NSApp.activate(ignoringOtherApps: true)
        WindowStates.shared.window(for: target)?.makeKeyAndOrderFront(nil)
    }

    /// A new-releases notification: the project's Security page on its
    /// Outdated view, in the window on that project (else the first).
    static func revealOutdatedFromAnywhere(projectID: UUID, terminals: TerminalStore) {
        let states = WindowStates.shared.all
        guard let root = terminals.findRoot(projectID),
              let target = states.first(where: { $0.selectedRootID == projectID }) ?? states.first else { return }
        target.selectRoot(root.id, store: terminals)
        target.currentTab = .projects
        target.selectLibraryItem(.security(projectPath: root.cwd))
        target.workspace(for: root).securityMode = .outdated
        NSApp.activate(ignoringOtherApps: true)
        WindowStates.shared.window(for: target)?.makeKeyAndOrderFront(nil)
    }

    /// Picks the window already on that project, else the active one.
    static func revealFromAnywhere(findingID: String, projectID: UUID?, terminals: TerminalStore) {
        let states = WindowStates.shared.all
        let target = states.first { $0.selectedRootID == projectID } ?? states.first
        guard let target else { return }
        reveal(findingID: findingID, projectID: projectID, in: target, terminals: terminals)
        WindowStates.shared.window(for: target)?.makeKeyAndOrderFront(nil)
    }
}
