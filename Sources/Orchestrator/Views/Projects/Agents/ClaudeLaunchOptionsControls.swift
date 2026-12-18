import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The New agent popover's Claude Code switches (`ClaudeLaunchOptions`):
/// Code Mode, channels and Chrome on one line, the permission mode under
/// them. Bound to `ClaudeLaunchOptionsStore`, so a change is remembered at
/// once and every agent the operator starts next uses it.
struct ClaudeLaunchOptionsControls: View {
    @Binding var options: ClaudeLaunchOptions
    /// The model picked beside them. On a local model (`LocalModels`) the
    /// three switches show what is launched (all off) and can't be
    /// changed; the saved choices are back with another model.
    var model: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            if LocalModels.named(model) != nil {
                switches(.constant(options.fitted(toModel: model)))
                    .disabled(true)
            } else {
                switches($options)
            }
            permissions
        }
    }

    private func switches(_ options: Binding<ClaudeLaunchOptions>) -> some View {
        Group {
            HStack(spacing: AppShellTokens.paddingL) {
                toggle("Code Mode", isOn: options.codeMode,
                       help: "Claude writes JavaScript that makes several tool calls in one step (experimental, Claude Code 2.1.323+). "
                           + "Can't use Claude in Chrome. A Code Mode session resumes only in Code Mode.")
                toggle("Channels", isOn: options.channels,
                       help: options.wrappedValue.channels
                           ? "The agent receives Orchestrator channel messages: tasks, send_agent_message, results."
                           : LocalModels.named(model) != nil
                               ? "Claude Code has no channels on a local model: messages are typed into the agent's prompt."
                               : "Off: no other agent can message this one.")
                // Shows what is launched: unchecked under Code Mode, the
                // saved choice back once Code Mode is off.
                toggle("Chrome", isOn: Binding(get: { options.wrappedValue.usesChrome }, set: { options.wrappedValue.chrome = $0 }),
                       help: options.wrappedValue.codeMode ? "Code Mode can't use Claude in Chrome." : "Claude in Chrome (--chrome).")
                    .disabled(options.wrappedValue.codeMode)
                Spacer(minLength: 0)
            }
        }
    }

    private var permissions: some View {
        Group {
            Picker("Permissions", selection: $options.permissionMode) {
                ForEach(ClaudePermissionMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .fixedSize()
            .help(options.permissionMode.help)
        }
    }

    private func toggle(_ title: String, isOn: Binding<Bool>, help: String) -> some View {
        Toggle(isOn: isOn) {
            Text(title).scaledFont(.system(size: 11))
        }
        .toggleStyle(.checkbox)
        .help(help)
    }
}
