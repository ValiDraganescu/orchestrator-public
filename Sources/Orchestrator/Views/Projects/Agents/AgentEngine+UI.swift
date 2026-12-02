import OrchestratorCore
import OrchestratorUI

extension AgentEngine {
    var mark: AgentEngineMark { self == .grok ? .grok : .claude }
}
