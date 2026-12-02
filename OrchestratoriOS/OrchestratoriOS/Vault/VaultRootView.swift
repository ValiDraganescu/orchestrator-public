import SwiftUI

/// Top of the vault flow. Routes between four states:
///   1. No vault on disk, the Mac holds one → Connect to remote vault.
///   2. No vault anywhere → Create Vault screen.
///   3. Vault exists, locked → Unlock screen.
///   4. Vault unlocked → Entry list.
///
/// The probe-before-create matters: the Mac's vault salt is in its hub,
/// and `connectToRemoteVault` adopts it so this device derives the SAME
/// vault key from the master password. Creating a fresh vault here would
/// mint a different salt and every synced entry would fail to decrypt.
struct VaultRootView: View {
    @EnvironmentObject private var vm: PasswordManagerViewModel
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Group {
            if vm.isUnlocked {
                EntryListView()
            } else if vm.vaultExists {
                UnlockView()
            } else if vm.forceLocalCreate {
                CreateVaultView()
            } else {
                switch vm.remoteProbe {
                case nil:
                    ProgressView("Asking your Mac for its vault…")
                        .task { vm.remoteProbe = await vm.probeRemoteVault() }
                case .remoteHasVault:
                    ConnectRemoteVaultView()
                case .remoteEmpty:
                    CreateVaultView()
                case .unreachable:
                    // Never silently route to Create when we couldn't ASK
                    // the Mac — creating here forks the KDF salt and
                    // locks this device out of the synced vault.
                    MacUnreachableView()
                case .macVaultLocked:
                    // Same rule: the Mac has a vault it hasn't shared yet.
                    MacUnreachableView(macVaultLocked: true)
                }
            }
        }
        // The enable prompt MUST live here, not on UnlockView: unlock()
        // flips isUnlocked before raising showTouchIDPrompt, which swaps
        // UnlockView out of the hierarchy — an alert attached there never
        // presents. This Group survives the swap and covers every path
        // that raises the prompt (unlock, connectToRemoteVault).
        .alert("Enable Face ID?", isPresented: $vm.showTouchIDPrompt) {
            Button("Enable") { vm.confirmEnableTouchID() }
            Button("Not Now", role: .cancel) { vm.dismissTouchIDPrompt() }
        } message: {
            Text("Unlock this vault with Face ID instead of typing your master password.")
        }
    }
}

/// Probe couldn't reach the Mac. Offer retry (the link often just hasn't
/// come up on a fresh launch) and an explicit, warned create-anyway escape
/// hatch.
struct MacUnreachableView: View {
    @EnvironmentObject private var vm: PasswordManagerViewModel
    var macVaultLocked = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(macVaultLocked ? "Unlock the vault on your Mac" : "Can't reach your Mac").font(.headline)
            Text(macVaultLocked
                 ? "Your Mac has a vault but hasn't shared it with this iPhone yet. Unlock it in Orchestrator on the Mac, then tap Retry."
                 : "Couldn't check whether your Mac already holds a vault. Retry once this iPhone is on the Mac's Wi-Fi and Orchestrator is running there — creating a vault now would disconnect this device from the synced one.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button("Retry") {
                vm.remoteProbe = nil // re-arms the probe .task
            }
            .buttonStyle(.borderedProminent)
            Button("Create a new local vault anyway", role: .destructive) {
                vm.forceCreateNewVaultLocally()
            }
            .font(.footnote)
        }
        .padding()
    }
}

/// The Mac already holds a vault. One password
/// field: `connectToRemoteVault` verifies it against the remote entries,
/// creates the local vault with the server's salt, hydrates, and unlocks.
struct ConnectRemoteVaultView: View {
    @EnvironmentObject private var vm: PasswordManagerViewModel
    @State private var password: String = ""
    @State private var error: String?
    @State private var isConnecting: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RevealableSecureField(label: "Master password", text: $password) {
                        Task { await connect() }
                    }
                } footer: {
                    Text("Your Mac already holds a vault. Enter the same master password you use on the Mac to sync it to this device.")
                }

                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        Task { await connect() }
                    } label: {
                        HStack {
                            if isConnecting {
                                ProgressView().controlSize(.small)
                            }
                            Text("Connect to Vault").frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(password.isEmpty || isConnecting)
                }

                Section {
                    Button("Create a new empty vault instead", role: .destructive) {
                        vm.forceCreateNewVaultLocally()
                    }
                } footer: {
                    Text("Only if you don't want the Mac's entries on this device.")
                }
            }
            .navigationTitle("Connect to Vault")
        }
    }

    private func connect() async {
        error = nil
        isConnecting = true
        defer { isConnecting = false }
        do {
            try await vm.connectToRemoteVault(password: password)
            password = ""
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Initial vault setup — happens after pairing if no local vault exists.
/// Same Argon2id KDF as the Mac so the user can later sync entries.
struct CreateVaultView: View {
    @EnvironmentObject private var vm: PasswordManagerViewModel
    @State private var password: String = ""
    @State private var confirm: String = ""
    @State private var error: String?
    @State private var isCreating: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RevealableSecureField(label: "Master password", text: $password)
                    RevealableSecureField(label: "Confirm password", text: $confirm)
                } footer: {
                    Text("This is the only password you'll need to remember. It can't be recovered if lost.")
                }

                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        Task { await create() }
                    } label: {
                        HStack {
                            if isCreating {
                                ProgressView().controlSize(.small)
                            }
                            Text("Create Vault").frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(password.isEmpty || password != confirm || isCreating)
                }
            }
            .navigationTitle("Create Vault")
        }
    }

    private func create() async {
        error = nil
        isCreating = true
        defer { isCreating = false }
        do {
            try await vm.createVault(password: password)
            password = ""
            confirm = ""
        } catch {
            self.error = error.localizedDescription
        }
    }
}
