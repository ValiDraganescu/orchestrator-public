import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorPasswordManager

/// Passwords ▸ Age: encrypt and decrypt files with age, the operator's key
/// pairs, and saved recipients (other people's public keys). Files are
/// picked from disk; a decrypted file opens in `AgeFileViewer` from memory
/// and touches disk only through Save Decrypted…. Keys and recipients are
/// vault items, so they sync with the iPhone. The age format itself is
/// `OrchestratorPasswordManager/Age` (interoperable with `age` / `rage`).
struct AgeWorkspaceView: View {
    @EnvironmentObject private var pwSelection: PasswordsSelectionState
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel

    /// The file the encrypt sheet is for.
    @State private var encryptTarget: AgeFileTarget?
    /// The file the decrypt sheet is for, with what its header says.
    @State private var decryptTarget: AgeDecryptTarget?
    @State private var isDropTargeted = false

    var body: some View {
        Group {
            if let file = passwordVM.ageOpenFile {
                AgeFileViewer(file: file, toast: toast)
                    .id(file.id)
            } else {
                tools
            }
        }
        .sheet(item: $encryptTarget) { target in
            AgeEncryptSheet(source: target.url, toast: toast)
                .environmentObject(passwordVM)
        }
        .sheet(item: $decryptTarget) { target in
            AgeDecryptSheet(source: target.url, header: target.header, toast: toast)
                .environmentObject(passwordVM)
        }
    }

    private var tools: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingXXL) {
                header
                filesCard
                AgeKeysCard(toast: toast)
                AgeRecipientsCard(toast: toast)
            }
            .padding(AppShellTokens.paddingXXL)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingXS) {
            Text("Age Encryption")
                .scaledFont(.title2.weight(.semibold))
            Text("Encrypt files to your keys or other people\u{2019}s, and open age files right here. Works with the age and rage command-line tools.")
                .scaledFont(.callout)
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var filesCard: some View {
        Card(title: "Files") {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                HStack(spacing: AppShellTokens.paddingM) {
                    Button {
                        pickFile(prompt: "Encrypt") { encryptTarget = AgeFileTarget(url: $0) }
                    } label: {
                        Label("Encrypt a File\u{2026}", systemImage: "lock.doc")
                    }
                    Button {
                        pickFile(prompt: "Decrypt") { decrypt($0) }
                    } label: {
                        Label("Decrypt a File\u{2026}", systemImage: "lock.open")
                    }
                    Spacer(minLength: 0)
                }
                Text("Or drop a file here: an age file is decrypted, anything else is encrypted. A decrypted file opens in the app and is written to disk only if you save it.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(AppShellTokens.paddingL)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppShellTokens.radiusSmall)
                .stroke(Color.accentColor, lineWidth: 2)
                .opacity(isDropTargeted ? 1 : 0)
                .allowsHitTesting(false)
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                Task { @MainActor in dropped(url) }
            }
            return true
        }
    }

    // MARK: - Actions

    private func pickFile(prompt: String, then: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            then(url)
        }
    }

    private func dropped(_ url: URL) {
        Task { @MainActor in
            if let header = try? await passwordVM.ageInspect(url) {
                decryptTarget = AgeDecryptTarget(url: url, header: header)
            } else {
                encryptTarget = AgeFileTarget(url: url)
            }
        }
    }

    private func decrypt(_ url: URL) {
        Task { @MainActor in
            do {
                decryptTarget = AgeDecryptTarget(url: url, header: try await passwordVM.ageInspect(url))
            } catch {
                toast("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    private func toast(_ message: String) {
        pwSelection.passwordToast = message
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await MainActor.run {
                if pwSelection.passwordToast == message { pwSelection.passwordToast = nil }
            }
        }
    }
}

struct AgeFileTarget: Identifiable {
    let id = UUID()
    let url: URL
}

struct AgeDecryptTarget: Identifiable {
    let id = UUID()
    let url: URL
    let header: Age.HeaderInfo
}
