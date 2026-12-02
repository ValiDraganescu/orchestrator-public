import AppKit
import OrchestratorCore
import OrchestratorPasswordManager
import OrchestratorUI
import SwiftUI

/// Manage a project's env sets: add / rename / delete sets, pick the one
/// new terminals start with, and edit each set's variables (kept in the
/// Keychain, `EnvSetVault`). Hoisted on `ProjectsDetail`
/// (`AppState.envSetsTarget`). Variable edits are saved on Done. A
/// variable can take its value from a Passwords entry shared with the
/// project (`EnvVarLink`, kept current by `VaultEnvLinkSync`).
struct EnvSetsSheet: View {
    @ObservedObject var root: RootProject
    let onDone: () -> Void
    @EnvironmentObject private var store: TerminalStore
    @EnvironmentObject private var passwordVM: PasswordManagerViewModel
    @EnvironmentObject private var shares: VaultShares

    @State private var selectedID: UUID?
    /// Edited variables per set, loaded from the vault on first view.
    @State private var drafts: [UUID: [EnvVar]] = [:]
    @State private var dirty: Set<UUID> = []
    @State private var revealed: Set<UUID> = []
    @State private var renameDraft = ""
    @State private var saveFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Environment Sets").scaledFont(.system(size: 15, weight: .semibold))
                Text(root.displayTitle).scaledFont(.system(size: 11)).foregroundStyle(AppShellTokens.secondaryInk)
            }
            HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
                setList
                    .frame(width: 180)
                Divider()
                Group {
                    if let id = selectedID, let set = root.envSet(id) {
                        editor(set)
                    } else {
                        Text(root.envSets.isEmpty ? "Add a set (local, stage, prod, …) with +." : "Select a set.")
                            .scaledFont(.system(size: 12))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(height: 360)
            Label("Values live in your Keychain and reach terminals through their environment, never a command line. A key button takes a value from a Passwords entry shared with this project, copied each time the vault is unlocked. New terminals of this project start with the active set; running ones keep theirs (right-click one to restart it with the new values).",
                  systemImage: "lock.fill")
                .scaledFont(.system(size: 11))
                .foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if saveFailed {
                    Label("Could not write to the Keychain.", systemImage: "exclamationmark.triangle.fill")
                        .scaledFont(.system(size: 11))
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel", action: onDone).keyboardShortcut(.cancelAction)
                Button("Done", action: saveAndClose).keyboardShortcut(.defaultAction)
            }
        }
        .padding(AppShellTokens.paddingXL)
        .frame(width: 720)
        .onAppear {
            select(root.activeEnvSetID ?? root.envSets.first?.id)
        }
    }

    // MARK: - Set list

    private var setList: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingS) {
            List(selection: Binding(get: { selectedID }, set: { select($0) })) {
                ForEach(root.envSets) { set in
                    HStack {
                        Text(set.name).scaledFont(.system(size: 12))
                        Spacer()
                        if root.activeEnvSetID == set.id {
                            Text("active")
                                .scaledFont(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.green)
                        }
                    }
                    .tag(Optional(set.id))
                }
            }
            .listStyle(.bordered)
            HStack(spacing: 4) {
                Button { addSet() } label: { Image(systemName: "plus") }
                    .help("New set")
                Button { deleteSelected() } label: { Image(systemName: "minus") }
                    .disabled(selectedID == nil)
                    .help("Delete set")
                Spacer()
            }
            .buttonStyle(.borderless)
        }
    }

    // MARK: - Editor

    private func editor(_ set: EnvSet) -> some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            HStack(spacing: AppShellTokens.paddingM) {
                TextField("Name", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .onSubmit { store.renameEnvSet(set.id, to: renameDraft, in: root) }
                Toggle("Active for new terminals", isOn: Binding(
                    get: { root.activeEnvSetID == set.id },
                    set: { store.setActiveEnvSet($0 ? set.id : nil, for: root) }
                ))
                .toggleStyle(.checkbox)
                Spacer()
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(binding(set.id)) { $v in
                        row($v, setID: set.id)
                    }
                    if (drafts[set.id] ?? []).isEmpty {
                        Text("No variables yet.")
                            .scaledFont(.system(size: 11))
                            .foregroundStyle(AppShellTokens.secondaryInk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                    }
                }
            }
            HStack(spacing: AppShellTokens.paddingM) {
                Button("Add Variable") { mutate(set.id) { $0.append(EnvVar(name: "", value: "")) } }
                Button("Paste .env") { importDotEnv(NSPasteboard.general.string(forType: .string) ?? "", into: set.id) }
                    .help("Add KEY=value lines from the clipboard")
                Button("Import .env File\u{2026}") { importDotEnvFile(into: set.id) }
                Spacer()
            }
        }
    }

    private func row(_ v: Binding<EnvVar>, setID: UUID) -> some View {
        let name = v.wrappedValue.name
        let invalid = !name.isEmpty && (!EnvSet.isValidName(name) || EnvSet.reservedNames.contains(name))
        let shown = revealed.contains(v.wrappedValue.id)
        return HStack(spacing: 6) {
            TextField("NAME", text: Binding(get: { v.wrappedValue.name }, set: { v.wrappedValue.name = $0; dirty.insert(setID) }))
                .textFieldStyle(.roundedBorder)
                .scaledFont(.system(size: 12, design: .monospaced))
                .frame(width: 200)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(invalid ? Color.red : .clear))
                .help(invalid ? (EnvSet.reservedNames.contains(name) ? "Reserved by Orchestrator — not injected" : "Not a valid variable name — not injected") : "")
            if let link = v.wrappedValue.link {
                linkedValue(link, value: v.wrappedValue.value, shown: shown)
                Button {
                    v.wrappedValue.link = nil
                    dirty.insert(setID)
                } label: {
                    Image(systemName: "character.cursor.ibeam")
                }
                .buttonStyle(.borderless)
                .help("Type the value instead (keeps the copied one)")
            } else {
                Group {
                    let value = Binding(get: { v.wrappedValue.value }, set: { v.wrappedValue.value = $0; dirty.insert(setID) })
                    if shown {
                        TextField("value", text: value)
                    } else {
                        SecureField("value", text: value)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .scaledFont(.system(size: 12, design: .monospaced))
                linkMenu(v, setID: setID)
            }
            Button {
                if shown { revealed.remove(v.wrappedValue.id) } else { revealed.insert(v.wrappedValue.id) }
            } label: {
                Image(systemName: shown ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .help(shown ? "Hide value" : "Show value")
            Button {
                let id = v.wrappedValue.id
                mutate(setID) { $0.removeAll { $0.id == id } }
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove variable")
        }
    }

    // MARK: - Passwords links

    /// A linked variable: where its value comes from and whether the copy
    /// is current, in place of the value field.
    private func linkedValue(_ link: EnvVarLink, value: String, shown: Bool) -> some View {
        let status = linkStatus(link, value: value)
        return HStack(spacing: 6) {
            Image(systemName: "key.fill")
                .scaledFont(.system(size: 10))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(link.entryTitle.isEmpty ? "Untitled" : link.entryTitle) \u{00B7} \(link.field.label)")
                    .scaledFont(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(shown && !value.isEmpty ? value : status.text)
                    .scaledFont(.system(size: 10, design: shown && !value.isEmpty ? .monospaced : .default))
                    .foregroundStyle(status.problem ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.08)))
    }

    private func linkStatus(_ link: EnvVarLink, value: String) -> (text: String, problem: Bool) {
        if !shares.isShared(link.entryID, with: root.id) {
            return ("Not shared with this project any more: not injected", true)
        }
        if passwordVM.isUnlocked {
            guard let entry = passwordVM.allEntries.first(where: { $0.id == link.entryID && !$0.isDeleted }) else {
                return ("The entry was deleted: not injected", true)
            }
            // Render path: checks the field exists without decrypting anything.
            if case .custom(let key) = link.field,
               !entry.customFields.contains(where: { $0.key == key && !$0.isDeleted }) {
                return ("The entry has no \u{201C}\(link.field.label)\u{201D} field any more: not injected", true)
            }
            return ("From Passwords, kept current", false)
        }
        return value.isEmpty
            ? ("Unlock Passwords once to copy the value: not injected until then", true)
            : ("Copied from Passwords the last time the vault was unlocked", false)
    }

    /// Key button: pick a field of an entry shared with this project.
    private func linkMenu(_ v: Binding<EnvVar>, setID: UUID) -> some View {
        Menu {
            if !passwordVM.isUnlocked {
                Text("Unlock Passwords to pick a value")
            } else if sharedEntries.isEmpty {
                Text("No Passwords entry is shared with this project.")
                Text("Share one from its page in Passwords (Share \u{25B8} \(root.displayTitle)).")
            } else {
                ForEach(sharedEntries, id: \.id) { entry in
                    Menu(entry.title.isEmpty ? "Untitled" : entry.title) {
                        ForEach(Self.fields(of: entry), id: \.self) { field in
                            Button(field.label) { link(v, to: entry, field: field, setID: setID) }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "key")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Take the value from Passwords")
    }

    private var sharedEntries: [PasswordEntry] {
        let ids = shares.entries(sharedWith: root.id)
        guard !ids.isEmpty else { return [] }
        return passwordVM.allEntries.filter { ids.contains($0.id) && !$0.isDeleted }
    }

    static func fields(of entry: PasswordEntry) -> [VaultField] {
        var out: [VaultField] = []
        if entry.hasPassword { out.append(.password) }
        if !entry.username.isEmpty { out.append(.username) }
        if !entry.url.isEmpty { out.append(.url) }
        for field in entry.customFields where !field.isDeleted && !field.key.isEmpty {
            out.append(.custom(field.key))
        }
        return out
    }

    private func link(_ v: Binding<EnvVar>, to entry: PasswordEntry, field: VaultField, setID: UUID) {
        v.wrappedValue.link = EnvVarLink(entryID: entry.id, field: field, entryTitle: entry.title)
        v.wrappedValue.value = field.value(in: VaultEnvLinkSync.values(entry, passwordVM: passwordVM)) ?? ""
        if v.wrappedValue.name.trimmingCharacters(in: .whitespaces).isEmpty {
            v.wrappedValue.name = Self.suggestedName(title: entry.title, field: field)
        }
        dirty.insert(setID)
    }

    /// `GitHub` + password → `GITHUB_PASSWORD`.
    static func suggestedName(title: String, field: VaultField) -> String {
        let raw = "\(title)_\(field.label)".uppercased()
        var name = ""
        for scalar in raw.unicodeScalars {
            if scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) {
                name.unicodeScalars.append(scalar)
            } else if !name.hasSuffix("_") {
                name.append("_")
            }
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if let first = name.unicodeScalars.first, CharacterSet.decimalDigits.contains(first) { name = "_" + name }
        return name.isEmpty ? "SECRET" : name
    }

    // MARK: - State

    private func binding(_ setID: UUID) -> Binding<[EnvVar]> {
        Binding(get: { drafts[setID] ?? [] }, set: { drafts[setID] = $0 })
    }

    private func mutate(_ setID: UUID, _ change: (inout [EnvVar]) -> Void) {
        var vars = drafts[setID] ?? []
        change(&vars)
        drafts[setID] = vars
        dirty.insert(setID)
    }

    private func select(_ id: UUID?) {
        commitRename()
        selectedID = id
        guard let id, let set = root.envSet(id) else { return }
        renameDraft = set.name
        if drafts[id] == nil { drafts[id] = EnvSetVault.vars(id) }
    }

    private func commitRename() {
        guard let id = selectedID, root.envSet(id) != nil else { return }
        store.renameEnvSet(id, to: renameDraft, in: root)
    }

    private func addSet() {
        let suggested = ["local", "stage", "prod"].first { name in
            !root.envSets.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        } ?? "env"
        let set = store.addEnvSet(named: suggested, to: root)
        if root.envSets.count == 1 { store.setActiveEnvSet(set.id, for: root) }
        drafts[set.id] = []
        select(set.id)
    }

    private func deleteSelected() {
        guard let id = selectedID, let set = root.envSet(id) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \u{201C}\(set.name)\u{201D}?"
        alert.informativeText = "Its variables are removed from your Keychain. Running terminals keep the values they started with."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.deleteEnvSet(id, from: root)
        drafts[id] = nil
        dirty.remove(id)
        selectedID = nil
        select(root.envSets.first?.id)
    }

    /// Merge `.env` lines: an existing name takes the imported value.
    private func importDotEnv(_ text: String, into setID: UUID) {
        let parsed = EnvVar.parseDotEnv(text)
        guard !parsed.isEmpty else { NSSound.beep(); return }
        mutate(setID) { vars in
            for p in parsed {
                if let i = vars.firstIndex(where: { $0.name == p.name }) {
                    vars[i].value = p.value
                } else {
                    vars.append(p)
                }
            }
        }
    }

    private func importDotEnvFile(into setID: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: root.cwd)
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        importDotEnv(text, into: setID)
    }

    private func saveAndClose() {
        commitRename()
        var ok = true
        for id in dirty where root.envSet(id) != nil {
            let vars = (drafts[id] ?? []).filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { EnvVar(name: $0.name.trimmingCharacters(in: .whitespaces), value: $0.value, link: $0.link) }
            ok = store.saveEnvSetVars(id, vars: vars, in: root) && ok
        }
        guard ok else { saveFailed = true; return }
        onDone()
    }
}
