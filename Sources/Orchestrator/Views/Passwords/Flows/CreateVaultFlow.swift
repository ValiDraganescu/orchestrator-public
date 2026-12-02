import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// First-launch master-password creation screen for the Passwords tab.
///
/// Visually adopts DesignLab's centered-card pattern (rounded panel on
/// `AppShellTokens.contentBackground`) while preserving the prior validation
/// rules from `PasswordCreateVaultView`: password + confirm match, error
/// banner, in-progress spinner.
struct CreateVaultFlow: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel

    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var isCreating = false
    @State private var errorMessage: String?
    @FocusState private var passwordFocused: Bool

    /// When non-nil, an alternate connect-remote affordance is shown.
    /// Caller controls visibility by passing `nil` if the link has no
    /// vault yet.
    let onConnectRemote: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(spacing: AppShellTokens.paddingXXL) {
                heroHeader
                card
                if isCreating { progressRow }
            }
            .padding(AppShellTokens.paddingXXL)
            .frame(maxWidth: 480, alignment: .center)
            .frame(maxWidth: .infinity)
        }
        .onAppear { passwordFocused = true }
    }

    private var heroHeader: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "lock.shield")
                .scaledFont(.system(size: 48, weight: .regular))
                .foregroundStyle(.tint)
            Text("Create Vault")
                .scaledFont(.title2.weight(.semibold))
            Text("Choose a strong master password \u{2014} there's no recovery if you forget it.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, AppShellTokens.paddingL)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            SecureField("Master Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .focused($passwordFocused)

            SecureField("Confirm Password", text: $confirmPassword)
                .textFieldStyle(.roundedBorder)
                .onSubmit { createVault() }

            if let errorMessage {
                Text(errorMessage)
                    .scaledFont(.caption)
                    .foregroundStyle(.red)
            }

            HStack(spacing: AppShellTokens.paddingM) {
                Button {
                    createVault()
                } label: {
                    Label("Create Vault", systemImage: "plus.circle")
                }
                .buttonStyle(.glassProminent)
                .disabled(!canCreate || isCreating)
                .keyboardShortcut(.return, modifiers: [])

                if let onConnectRemote {
                    Button(action: onConnectRemote) {
                        Label("Connect to remote vault", systemImage: "icloud.and.arrow.down")
                    }
                    .buttonStyle(.glass)
                    .disabled(isCreating)
                }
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
            Text("Deriving key\u{2026}")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
    }

    private var canCreate: Bool {
        !password.isEmpty && password == confirmPassword
    }

    private func createVault() {
        guard canCreate else {
            errorMessage = password.isEmpty ? "Password is required" : "Passwords don't match"
            return
        }
        isCreating = true
        errorMessage = nil
        let pwd = password

        Task {
            do {
                try await passwordVM.createVault(password: pwd)
                password = ""
                confirmPassword = ""
                isCreating = false
            } catch {
                errorMessage = error.localizedDescription
                isCreating = false
                passwordFocused = true
            }
        }
    }
}
