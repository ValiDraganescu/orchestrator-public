import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Full unlock screen. Replaces the read-only stub `UnlockPromptView`
/// that used to live in `PasswordsDetail.swift`. 
/// `PasswordUnlockView` behavior: SecureField + Unlock button, biometric
/// quick-unlock, "Unlock & enable Touch ID" affordance, and the alert that
/// confirms Touch ID enrollment after a regular password unlock.
struct UnlockFlow: View {
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel

    @State private var password = ""
    @State private var isUnlocking = false
    @State private var showPassword = false
    @State private var touchIDErrorMessage: String?
    /// PRD_21 US-1/US-2 tamper alert. Bound to a separate `Bool` instead
    /// of the inline `passwordVM.errorMessage` path because the spec
    /// requires a modal with NO retry affordance — the inline path leaves
    /// the unlock button live, which would let the user retry into the
    /// same failure.
    @State private var tamperedAlertShown = false
    @FocusState private var passwordFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: AppShellTokens.paddingXXL) {
                heroHeader
                card
                if isUnlocking { progressRow }
                if let message = touchIDErrorMessage {
                    Text(message)
                        .scaledFont(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                if let message = passwordVM.errorMessage {
                    Text(message)
                        .scaledFont(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
            }
            .padding(AppShellTokens.paddingXXL)
            .frame(maxWidth: 480, alignment: .center)
            .frame(maxWidth: .infinity)
        }
        .onAppear { passwordFocused = true }
        .alert("Enable Touch ID?", isPresented: $passwordVM.showTouchIDPrompt) {
            Button("Enable") { passwordVM.confirmEnableTouchID() }
            Button("Not Now", role: .cancel) { passwordVM.dismissTouchIDPrompt() }
        } message: {
            Text("Use Touch ID to unlock your vault on subsequent sessions. The master password is stored in Keychain.")
        }
        // PRD_21: tamper alert is a single dismiss button — no "Retry",
        // no "Try Again". The user's only correct next step is to restore
        // from backup or contact support; another unlock attempt against
        // the same broken header will fail identically.
        .alert(
            "Vault file integrity check failed",
            isPresented: $tamperedAlertShown
        ) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Vault file appears to have been modified outside of Orchestrator \u{2014} restore from backup or contact support.")
        }
    }

    private var heroHeader: some View {
        VStack(spacing: AppShellTokens.paddingM) {
            Image(systemName: "lock.shield")
                .scaledFont(.system(size: 48, weight: .regular))
                .foregroundStyle(.tint)
            Text("Vault Locked")
                .scaledFont(.title2.weight(.semibold))
            Text("Enter your master password to unlock.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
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
                .onSubmit { unlock() }

                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
            }

            HStack(spacing: AppShellTokens.paddingM) {
                Button {
                    unlock()
                } label: {
                    Label("Unlock", systemImage: "lock.open")
                }
                .buttonStyle(.glassProminent)
                .disabled(password.isEmpty || isUnlocking)
                .keyboardShortcut(.return, modifiers: [])

                if biometricQuickUnlockAvailable {
                    Button {
                        unlockWithTouchID()
                    } label: {
                        Image(systemName: "touchid")
                    }
                    .buttonStyle(.glass)
                    .disabled(isUnlocking)
                    .help("Unlock with Touch ID")
                }
                Spacer()
            }

            if biometricEnrollOfferAvailable {
                Button {
                    unlockAndEnableTouchID()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "touchid")
                        Text("Unlock & enable Touch ID")
                            .scaledFont(.caption)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(password.isEmpty || isUnlocking)
                .help("Unlock with the master password and enable Touch ID for future unlocks")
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

    private var biometricQuickUnlockAvailable: Bool {
        passwordVM.isBiometricsAvailable
            && passwordVM.isBiometricsEnabled
            && !passwordVM.requirePasswordNextUnlock
    }

    private var biometricEnrollOfferAvailable: Bool {
        passwordVM.isBiometricsAvailable && !passwordVM.isBiometricsEnabled
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        isUnlocking = true
        touchIDErrorMessage = nil
        let pwd = password
        let offerTouchID = passwordVM.isBiometricsAvailable && !passwordVM.isBiometricsEnabled

        Task {
            do {
                try await passwordVM.unlock(password: pwd, offerTouchID: offerTouchID)
                password = ""
                isUnlocking = false
            } catch PasswordManagerError.headerTampered {
                presentTamperedAlert()
            } catch {
                passwordVM.errorMessage = error.localizedDescription
                password = ""
                isUnlocking = false
                passwordFocused = true
            }
        }
    }

    /// Unlock then immediately enable Touch ID. Flow:
    /// suppress the offer-confirm alert and call `enableBiometrics`
    /// directly because the user already explicitly opted in.
    private func unlockAndEnableTouchID() {
        guard !password.isEmpty else { return }
        let pwd = password
        isUnlocking = true
        touchIDErrorMessage = nil

        Task {
            do {
                try await passwordVM.unlock(password: pwd, offerTouchID: false)
                do {
                    try passwordVM.enableBiometrics(password: pwd)
                } catch {
                    touchIDErrorMessage = "Could not enable Touch ID: \(error.localizedDescription)"
                }
                password = ""
                isUnlocking = false
            } catch PasswordManagerError.headerTampered {
                presentTamperedAlert()
            } catch {
                passwordVM.errorMessage = error.localizedDescription
                password = ""
                isUnlocking = false
                passwordFocused = true
            }
        }
    }

    private func unlockWithTouchID() {
        guard !isUnlocking else { return }
        isUnlocking = true
        touchIDErrorMessage = nil

        Task {
            do {
                try await passwordVM.unlockWithBiometrics()
                password = ""
                isUnlocking = false
            } catch PasswordManagerError.headerTampered {
                // PRD_21: biometric unlock that fails HMAC verify must NOT
                // fall back to a password prompt. Surface the tamper alert
                // and stop — the user's next step is restore-from-backup,
                // not retry.
                presentTamperedAlert()
            } catch let error as BiometricError {
                isUnlocking = false
                if !error.shouldSilentlyFallback {
                    touchIDErrorMessage = error.localizedDescription
                }
                passwordFocused = true
            } catch {
                passwordVM.errorMessage = error.localizedDescription
                isUnlocking = false
                passwordFocused = true
            }
        }
    }

    /// Common tamper-alert presenter: clears the password field, stops
    /// the unlocking spinner, and raises the modal. Does NOT refocus the
    /// password field — that would invite the user to type again, which
    /// is precisely the affordance the PRD says not to offer.
    private func presentTamperedAlert() {
        password = ""
        isUnlocking = false
        tamperedAlertShown = true
    }
}
