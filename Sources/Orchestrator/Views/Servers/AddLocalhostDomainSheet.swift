import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Two-field form for mapping a new https://<name>.localhost domain to
/// a local port. Validation mirrors `create_localhost_subdomain`'s
/// (same `LocalhostSubdomains.normalize*` helpers); the actual write is
/// done by `setup-local-https.sh` in a spawned terminal — the sheet
/// only hands the normalized pair to `onCreate`.
struct AddLocalhostDomainSheet: View {
    let canSpawn: Bool
    let onCreate: (_ label: String, _ target: String) -> Void
    let onDismiss: () -> Void

    @State private var subdomain = ""
    @State private var port = ""

    private var normalizedLabel: String? {
        LocalhostSubdomains.normalizeSubdomain(subdomain)
    }
    private var normalizedTarget: String? {
        LocalhostSubdomains.normalizeTarget(port)
    }
    private var isValid: Bool {
        normalizedLabel != nil && normalizedTarget != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            Text("Add Localhost Domain")
                .scaledFont(.headline)

            Form {
                TextField("Subdomain", text: $subdomain, prompt: Text("backend"))
                TextField("Port", text: $port, prompt: Text("8080"))
            }
            .formStyle(.columns)
            .textFieldStyle(.roundedBorder)

            Text(previewLine)
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)

            Text("Runs setup-local-https.sh in a project terminal. First-time setup asks for sudo (port 443, LaunchDaemon install).")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onDismiss() }
                Button("Create") {
                    if let label = normalizedLabel, let target = normalizedTarget {
                        onCreate(label, target)
                        onDismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid || !canSpawn)
            }
        }
        .padding(AppShellTokens.paddingXXL)
        .frame(width: 420)
    }

    private var previewLine: String {
        if let label = normalizedLabel, let target = normalizedTarget {
            return "https://\(label).localhost → \(target)"
        }
        if !subdomain.isEmpty, normalizedLabel == nil {
            return "Subdomain must be a bare [A-Za-z0-9_-]+ label"
        }
        if !port.isEmpty, normalizedTarget == nil {
            return "Port must be 1–65535"
        }
        return "https://<subdomain>.localhost → localhost:<port>"
    }
}
