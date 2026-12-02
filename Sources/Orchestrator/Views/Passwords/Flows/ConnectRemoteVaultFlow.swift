import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Shown when no local vault exists but the phone link already holds one
/// (the KDF salt is set remotely). 
/// `PasswordConnectRemoteView` behavior: enter master password to adopt
/// the remote vault, or escape into the local-create path with a
/// confirm-alert.
struct ConnectRemoteVaultFlow: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel

    @State private var password = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @State private var showCreateLocalConfirm = false
    @State private var showPassword = false
    @FocusState private var passwordFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: AppShellTokens.paddingXXL) {
                heroHeader
                card
                if isConnecting { progressRow }
                escapeHatch
            }
            .padding(AppShellTokens.paddingXXL)
            .frame(maxWidth: 480, alignment: .center)
            .frame(maxWidth: .infinity)
        }
        .onAppear { passwordFocused = true }
        .alert("Create a separate local vault?", isPresented: $showCreateLocalConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Create New", role: .destructive) {
                passwordVM.forceCreateNewVaultLocally()
            }
        } message: {
            Text("This won't touch the remote vault. You'll have a separate local vault until you push it up \u{2014} and the first sync will conflict with the remote data.")
        }
    }

    private var heroHeader: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "icloud.and.arrow.down")
                .scaledFont(.system(size: 48, weight: .regular))
                .foregroundStyle(.tint)
            Text("Connect to Remote Vault")
                .scaledFont(.title2.weight(.semibold))
            Text("Your iPhone already synced a vault to this Mac. Enter the master password to adopt it here.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, AppShellTokens.paddingL)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            HStack(spacing: AppShellTokens.paddingS) {
                Group {
                    if showPassword {
                        TextField("Master Password", text: $password)
                    } else {
                        SecureField("Master Password", text: $password)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .focused($passwordFocused)
                .onSubmit { connect() }

                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(showPassword ? "Hide password" : "Show password")
            }

            if let errorMessage {
                Text(errorMessage)
                    .scaledFont(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button {
                    connect()
                } label: {
                    Label("Connect", systemImage: "link")
                }
                .buttonStyle(.glassProminent)
                .disabled(password.isEmpty || isConnecting)
                .keyboardShortcut(.return, modifiers: [])

                Button {
                    Task {
                        passwordVM.resetRemoteProbe()
                        let result = await passwordVM.probeRemoteVault()
                        passwordVM.remoteProbe = result
                    }
                } label: {
                    Label("Re-check", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.glass)
                .disabled(isConnecting)
                Spacer()
            }
        }
        .padding(AppShellTokens.paddingXL)
        .background(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .fill(AppShellTokens.panelBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous)
                .stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth)
        )
    }

    private var progressRow: some View {
        HStack(spacing: AppShellTokens.paddingS) {
            ProgressView().controlSize(.small)
            Text("Deriving key & pulling entries\u{2026}")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
    }

    private var escapeHatch: some View {
        VStack(spacing: AppShellTokens.paddingXS) {
            Text("Don't have the master password?")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
            Button {
                showCreateLocalConfirm = true
            } label: {
                Text("Create new vault instead")
            }
            .buttonStyle(.borderless)
            .disabled(isConnecting)
        }
    }

    private func connect() {
        guard !password.isEmpty else { return }
        isConnecting = true
        errorMessage = nil
        let pwd = password

        Task {
            do {
                try await passwordVM.connectToRemoteVault(password: pwd)
                password = ""
                isConnecting = false
            } catch {
                errorMessage = error.localizedDescription
                password = ""
                isConnecting = false
                passwordFocused = true
            }
        }
    }
}
