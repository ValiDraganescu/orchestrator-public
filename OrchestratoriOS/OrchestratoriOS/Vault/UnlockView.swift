import SwiftUI

/// Unlock screen. Offers Face ID when enabled — falls back to password
/// silently on cancel/fallback errors, and surfaces the real failure on
/// hard errors (lockout, configuration changes).
struct UnlockView: View {
    @EnvironmentObject private var vm: PasswordManagerViewModel
    @State private var password: String = ""
    @State private var error: String?
    @State private var isUnlocking: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RevealableSecureField(label: "Master password", text: $password) {
                        Task { await unlockWithPassword() }
                    }
                }

                // Why the vault locked itself, or why its key couldn't
                // switch (`PasswordManagerViewModel+VaultKey`).
                if let notice = vm.vaultKeyNotice {
                    Section {
                        Label(notice, systemImage: "lock.shield")
                            .foregroundStyle(.orange)
                    }
                }

                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        Task { await unlockWithPassword() }
                    } label: {
                        HStack {
                            if isUnlocking {
                                ProgressView().controlSize(.small)
                            }
                            Text("Unlock").frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(password.isEmpty || isUnlocking)

                    // On iOS, Face ID counts as full re-auth: offer it whenever
                    // enabled, regardless of requirePasswordNextUnlock (that flag
                    // exists for the Mac's convenience-Touch-ID policy; on a phone
                    // it would gate biometrics on nearly every unlock).
                    if vm.isBiometricsEnabled {
                        Button {
                            Task { await unlockWithBiometrics() }
                        } label: {
                            Label("Unlock with Face ID", systemImage: "faceid")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(isUnlocking)
                    }
                }
            }
            .navigationTitle("Unlock")
            .task {
                // Auto-fire Face ID whenever enabled — see comment above.
                if vm.isBiometricsEnabled {
                    await unlockWithBiometrics()
                }
            }
            // The "Enable Face ID?" alert lives on VaultRootView — unlock()
            // flips isUnlocked before raising it, which unmounts this view,
            // so an alert attached here never presents.
        }
    }

    private func unlockWithPassword() async {
        error = nil
        isUnlocking = true
        defer { isUnlocking = false }
        do {
            try await vm.unlock(password: password)
            password = ""
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func unlockWithBiometrics() async {
        error = nil
        isUnlocking = true
        defer { isUnlocking = false }
        do {
            try await vm.unlockWithBiometrics()
        } catch let bioError as BiometricError {
            // Silent fallback for cancel / user-fallback — let the user type.
            if !bioError.shouldSilentlyFallback {
                error = bioError.localizedDescription
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
