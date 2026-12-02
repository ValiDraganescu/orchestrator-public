import OrchestratorCore
import SwiftUI
import OrchestratorUI

/// Settings → Extension tab. Lets the user point a Chrome or Firefox
/// extension at the bundled `orc` binary as a native messaging host.
/// Mirrors the section-style layout used by `BridgeSettings` — vertical
/// `VStack` of subhead-prefixed blocks inside a `ScrollView`, single
/// status line at the bottom.
///
/// State flow: `reload()` snapshots `BrowserExtensionInstaller.checkStatus`
/// into `@State` on appear and after every install, so the status pills
/// stay in sync with the manifests on disk without observers.
struct BrowserExtensionSettings: View {
    @State private var chromeExtensionId: String = ""
    @State private var firefoxExtensionId: String = ""
    @State private var status: BrowserExtensionInstaller.Status = .init(
        chromeInstalled: false,
        chromeExtensionId: nil,
        firefoxInstalled: false,
        firefoxExtensionId: nil,
        hostBinaryPath: nil
    )
    @State private var statusLine: String?
    @State private var statusIsError: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                chromeSection
                firefoxSection
                diagnosticsSection
                installInstructions
                if let statusLine {
                    Text(statusLine)
                        .scaledFont(.caption)
                        .foregroundStyle(statusIsError ? .red : .green)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { reload() }
    }

    // MARK: - Chrome

    private var chromeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Chrome")
                .scaledFont(.subheadline).bold()
            TextField("Extension ID (32 lowercase letters)", text: $chromeExtensionId)
                .textFieldStyle(.roundedBorder)
                .disableAutocorrection(true)
            HStack(spacing: 8) {
                Button("Install") { installChrome() }
                    .buttonStyle(.borderedProminent)
                    .disabled(chromeExtensionId.trimmingCharacters(in: .whitespaces).isEmpty)
                chromePill
                Spacer()
            }
            Text("Manifest: \(BrowserExtensionInstaller.chromeManifestPath)")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var chromePill: some View {
        let entered = chromeExtensionId.trimmingCharacters(in: .whitespaces)
        if !status.chromeInstalled {
            pill("Not installed", color: .secondary)
        } else if let id = status.chromeExtensionId {
            if !entered.isEmpty && entered != id {
                pill("Installed for a different extension ID — reinstall to update", color: .orange)
            } else {
                pill("Installed for ID \(id)", color: .green)
            }
        } else {
            pill("Installed (no extension ID parsed)", color: .orange)
        }
    }

    // MARK: - Firefox

    private var firefoxSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Firefox")
                .scaledFont(.subheadline).bold()
            TextField("Extension ID (e.g. orchestrator@orchestrator.dev)", text: $firefoxExtensionId)
                .textFieldStyle(.roundedBorder)
                .disableAutocorrection(true)
            HStack(spacing: 8) {
                Button("Install") { installFirefox() }
                    .buttonStyle(.borderedProminent)
                    .disabled(firefoxExtensionId.trimmingCharacters(in: .whitespaces).isEmpty)
                firefoxPill
                Spacer()
            }
            Text("Manifest: \(BrowserExtensionInstaller.firefoxManifestPath)")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var firefoxPill: some View {
        let entered = firefoxExtensionId.trimmingCharacters(in: .whitespaces)
        if !status.firefoxInstalled {
            pill("Not installed", color: .secondary)
        } else if let id = status.firefoxExtensionId {
            if !entered.isEmpty && entered != id {
                pill("Installed for a different extension ID — reinstall to update", color: .orange)
            } else {
                pill("Installed for ID \(id)", color: .green)
            }
        } else {
            pill("Installed (no extension ID parsed)", color: .orange)
        }
    }

    // MARK: - Diagnostics

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Diagnostics")
                .scaledFont(.subheadline).bold()
            HStack(alignment: .firstTextBaseline) {
                Text("orc binary:")
                    .foregroundStyle(AppShellTokens.secondaryInk)
                Text(status.hostBinaryPath ?? "Not found")
                    .scaledFont(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(status.hostBinaryPath == nil ? .red : .primary)
            }
            Text("Native host = the bundled `orc` binary. Chrome/Firefox launch it on extension events; it bridges to the running app via the control socket.")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Install instructions

    private var installInstructions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Loading the extension")
                .scaledFont(.subheadline).bold()
            Text("Open `chrome://extensions`, enable Developer mode, click Load Unpacked, and pick `<repo>/extension/dist/chrome/`. Copy the extension ID Chrome assigns it into the field above and click Install. For Firefox use `about:debugging` → This Firefox → Load Temporary Add-on.")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Helpers

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .scaledFont(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func reload() {
        status = BrowserExtensionInstaller.checkStatus()
        // Pre-fill the fields with whatever's already on disk so the user
        // sees what's installed and can edit-then-reinstall in one step.
        if chromeExtensionId.isEmpty, let id = status.chromeExtensionId {
            chromeExtensionId = id
        }
        if firefoxExtensionId.isEmpty, let id = status.firefoxExtensionId {
            firefoxExtensionId = id
        }
    }

    private func installChrome() {
        let id = chromeExtensionId.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { return }
        do {
            try BrowserExtensionInstaller.installChrome(extensionId: id)
            setStatus("Chrome native host installed.", isError: false)
        } catch {
            setStatus("Chrome install failed: \(error.localizedDescription)", isError: true)
        }
        reload()
    }

    private func installFirefox() {
        let id = firefoxExtensionId.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { return }
        do {
            try BrowserExtensionInstaller.installFirefox(extensionId: id)
            setStatus("Firefox native host installed.", isError: false)
        } catch {
            setStatus("Firefox install failed: \(error.localizedDescription)", isError: true)
        }
        reload()
    }

    private func setStatus(_ message: String, isError: Bool) {
        statusLine = message
        statusIsError = isError
    }
}
