import AppKit
import SwiftUI
import OrchestratorUI
import UserNotifications

/// Settings → Notifications: whether a Team agent waiting on you raises a macOS
/// notification (`AgentNotifier`).
struct NotificationSettings: View {
    @AppStorage(AgentNotifier.needsInputKey) private var needsInput = true
    @State private var authorization: UNAuthorizationStatus?

    var body: some View {
        Form {
            Section("Team agents") {
                Toggle("When an agent needs your input", isOn: $needsInput)
                Text("A question, a permission or plan-approval dialog, or a turn that ends asking you something.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text("Only questions notify: an agent that just finishes doesn't. Not shown for the agent you're already looking at.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            if authorization == .denied {
                Section {
                    HStack {
                        Text("Notifications are turned off for Orchestrator in System Settings.")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            guard Bundle.main.bundleURL.pathExtension == "app" else { return }
            authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
}
