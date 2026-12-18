import OrchestratorCore
import SwiftUI

/// The model and effort pickers of a new agent, for the engines whose CLI
/// takes them (`AgentLaunchCatalog`): the "+" menu, New Agent and the
/// worktree sheet all use this one. An empty value reads "Default" (no
/// flag passed); `allowsDefault` offers it even when it isn't picked (the
/// PR reviewer, whose agent file has its own).
struct ModelEffortPickers: View {
    let engine: AgentEngine
    @Binding var model: String
    @Binding var effort: String
    var allowsDefault = false

    var body: some View {
        if AgentLaunchCatalog.supportsModel(engine) {
            Picker("Model", selection: $model) {
                ForEach(options(AgentLaunchCatalog.models(engine), current: model), id: \.self) { value in
                    Text(value.isEmpty ? "Default" : value).tag(value)
                }
            }
            .onChange(of: model) { _, _ in fitEffort() }
        }
        if AgentLaunchCatalog.supportsEffort(engine), !AgentLaunchCatalog.efforts(engine, model: model).isEmpty {
            Picker("Effort", selection: $effort) {
                ForEach(options(AgentLaunchCatalog.efforts(engine, model: model), current: effort), id: \.self) { value in
                    Text(value.isEmpty ? "Default" : value).tag(value)
                }
            }
        }
    }

    private func options(_ base: [String], current: String) -> [String] {
        let list = AgentLaunchCatalog.choices(base, keeping: current)
        return allowsDefault || current.isEmpty ? [""] + list : list
    }

    /// A model that doesn't take the picked effort moves it to the default.
    private func fitEffort() {
        let fitted = AgentLaunchCatalog.fitted(AgentLaunchConfig(engine: engine, model: model, effort: effort))
        let value = fitted.effort ?? ""
        if value != effort { effort = value }
    }
}
