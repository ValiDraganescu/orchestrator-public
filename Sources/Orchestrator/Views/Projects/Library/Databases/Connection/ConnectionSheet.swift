import SwiftUI
import OrchestratorCore
import OrchestratorDatabases
import OrchestratorUI

/// Screen 2: a new or edited connection of this project. Hoisted on the
/// Databases page (`DatabasesPageModel.connectionSheet`), never on a row.
struct ConnectionSheet: View {
    @ObservedObject var root: RootProject
    let workspace: DatabaseWorkspace
    @State var draft: ConnectionDraft
    let onDone: () -> Void
    @EnvironmentObject private var store: DatabaseExplorerStore
    @State private var envVariables: [String] = []
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String)?
    @State private var saveError: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: AppShellTokens.paddingXL) {
                    if let origin = draft.addedBy { addedByBanner(origin) }
                    general
                    password
                    ssl
                    tunnel
                    policy
                    introspection
                    if let testResult { testBanner(testResult) }
                }
                .padding(AppShellTokens.paddingXL)
            }
            Divider()
            footer
        }
        .frame(width: 720, height: 760)
        .background(AppShellTokens.panelBackground, in: Rectangle())
        .task(id: draft.envSetID) {
            guard let id = draft.envSetID else { envVariables = []; return }
            // Keychain read: off the main actor.
            let names = await Task.detached { EnvSetVault.vars(id).map(\.name) }.value
            envVariables = names.sorted()
            if draft.envVariable.isEmpty, let pick = names.first(where: { $0 == "PGPASSWORD" || $0 == "DATABASE_URL" }) {
                draft.envVariable = pick
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "cylinder.split.1x2").foregroundStyle(DatabasesStyle.link)
            Text(draft.existing == nil ? "New PostgreSQL connection" : "Edit \(draft.existing!.name)")
                .scaledFont(.system(size: 15, weight: .semibold))
            Text("in \(root.displayTitle)").scaledFont(.system(size: 15)).foregroundStyle(AppShellTokens.secondaryInk)
            Spacer()
            if let from = draft.detectedFrom {
                Text("Detected from \(from)").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingL)
    }

    /// An agent added it (`db_connection_add`): only authentication is left.
    private func addedByBanner(_ origin: AgentOrigin) -> some View {
        HStack(alignment: .top, spacing: AppShellTokens.paddingM) {
            Image(systemName: "key.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Added by \(origin.name)\(origin.projectName.map { " (\($0))" } ?? "")")
                    .scaledFont(.system(size: 12.5, weight: .semibold))
                Text("Check what it filled in, choose where the password comes from, then Save. Nothing connects through it until you do.")
                    .scaledFont(.system(size: 11.5)).foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer(minLength: 0)
        }
        .padding(AppShellTokens.paddingL)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Sections

    private var general: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            labeled("Paste a URL to fill the fields") {
                TextField("postgres://user@host:5432/db?sslmode=prefer", text: $draft.url)
                    .textFieldStyle(.plain)
                    .scaledFont(.system(size: 12, design: .monospaced))
                    .databaseField()
                    .onChange(of: draft.url) { _, value in draft.apply(url: value) }
            }
            HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
                labeled("Name") { plainField("local", $draft.name) }
                labeled("Environment") {
                    HStack(spacing: 6) {
                        ForEach(DatabaseEnvironment.allCases, id: \.self) { env in
                            choice(selected: draft.environment == env) {
                                draft.setEnvironment(env)
                            } label: {
                                HStack(spacing: 6) { EnvDot(environment: env); Text(env.title) }
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
                labeled("Host") { plainField("localhost", $draft.host) }
                labeled("Port") { plainField("5432", $draft.port) }.frame(width: 110)
            }
            HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
                labeled("Database") { plainField("app_dev", $draft.database) }
                labeled("User") { plainField("postgres", $draft.user) }
            }
        }
    }

    private var password: some View {
        labeled("Password comes from") {
            VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
                HStack(spacing: 6) {
                    ForEach(ConnectionDraft.PasswordKind.allCases) { kind in
                        choice(selected: draft.passwordKind == kind) { draft.passwordKind = kind } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.title).scaledFont(.system(size: 12, weight: .semibold))
                                Text(kind.detail).scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.secondaryInk)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                switch draft.passwordKind {
                case .keychain:
                    SecureField(draft.existing == nil ? "Password" : "Leave empty to keep the saved password", text: $draft.password)
                        .textFieldStyle(.plain)
                        .databaseField()
                case .envSet:
                    if root.envSets.isEmpty {
                        Text("This project has no env sets (Project ▸ Environment).").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                    } else {
                        HStack {
                            Picker("Set", selection: $draft.envSetID) {
                                Text("Pick a set").tag(UUID?.none)
                                ForEach(root.envSets) { Text($0.name).tag(UUID?.some($0.id)) }
                            }
                            Picker("Variable", selection: $draft.envVariable) {
                                Text("Pick a variable").tag("")
                                ForEach(envVariables, id: \.self) { Text($0).tag($0) }
                            }
                            .disabled(draft.envSetID == nil)
                        }
                        Text("A variable holding a whole postgres:// URL (DATABASE_URL) works too: its password is used.")
                            .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                    }
                case .pgpass:
                    Text("Read from ~/.pgpass (or $PGPASSFILE) when connecting.").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                case .none:
                    Text("No password is sent (trust or peer authentication).").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
        }
    }

    private var ssl: some View {
        labeled("SSL mode") {
            Picker("", selection: $draft.sslMode) {
                ForEach(SSLMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .frame(width: 200)
        }
    }

    private var tunnel: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingM) {
            Toggle("Connect through an SSH tunnel", isOn: $draft.useTunnel)
            if draft.useTunnel {
                HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
                    labeled("SSH host") { plainField("bastion.example.com", $draft.tunnelHost) }
                    labeled("Port") { plainField("22", $draft.tunnelPort) }.frame(width: 90)
                    labeled("User") { plainField("optional", $draft.tunnelUser) }
                }
                labeled("Identity file") { plainField("~/.ssh/id_ed25519 (optional: the agent or ~/.ssh/config)", $draft.tunnelIdentity) }
                Text("The database host and port above are as seen from the SSH host.").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            }
        }
    }

    private var policy: some View {
        VStack(alignment: .leading, spacing: AppShellTokens.paddingL) {
            HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
                Text("Writes").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk).frame(width: 60, alignment: .leading)
                choice(selected: draft.writes == .readOnly) { draft.writes = .readOnly } label: {
                    option("Read-only", "the server refuses every write")
                }
                choice(selected: draft.writes == .askEachTime) { draft.writes = .askEachTime } label: {
                    option("Allowed, ask each time", "dry run first, then you approve")
                }
            }
            HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
                Text("Agents").scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk).frame(width: 60, alignment: .leading)
                choice(selected: draft.agentAccess == .off) { draft.agentAccess = .off } label: { option("Off", "no db_* tools") }
                choice(selected: draft.agentAccess == .read) { draft.agentAccess = .read } label: { option("Read", "schema, queries, plans") }
                choice(selected: draft.agentAccess == .readWrite, enabled: draft.environment != .prod) { draft.agentAccess = .readWrite } label: {
                    option("Read + write", draft.environment == .prod ? "never on Prod" : "each write asks you")
                }
            }
            Text(draft.environment == .prod
                 ? "On a Prod connection agents only read: any change they write arrives in your Inbox and you run it yourself. There is no \"always allow\"."
                 : "There is no \"always allow\": every write is dry-run and waits for you. Any chat, in any project, can send SQL to this project's Inbox.")
                .scaledFont(.caption)
                .foregroundStyle(AppShellTokens.secondaryInk)
        }
        .padding(AppShellTokens.paddingL)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard).fill(DatabasesStyle.field))
    }

    private var introspection: some View {
        labeled("Schemas in the tree (comma-separated; empty = every non-system schema)") {
            plainField("public, billing", $draft.schemas)
        }
    }

    private func testBanner(_ result: (ok: Bool, text: String)) -> some View {
        HStack(spacing: 10) {
            Image(systemName: result.ok ? "checkmark" : "xmark.octagon")
                .foregroundStyle(result.ok ? DatabasesStyle.local : DatabasesStyle.prod)
            Text(result.text).scaledFont(.callout).textSelection(.enabled).lineLimit(6)
            Spacer()
        }
        .padding(AppShellTokens.paddingM)
        .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard)
            .fill((result.ok ? DatabasesStyle.local : DatabasesStyle.prod).opacity(0.12)))
    }

    private var footer: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            Button("Test Connection") { test() }.disabled(testing || !draft.problems.isEmpty)
            if testing { ProgressView().controlSize(.small) }
            if let saveError { Text(saveError).scaledFont(.caption).foregroundStyle(DatabasesStyle.prod).lineLimit(2) }
            else if !draft.problems.isEmpty {
                Text("Needs " + draft.problems.joined(separator: ", ")).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer()
            Button("Cancel", role: .cancel, action: onDone).keyboardShortcut(.cancelAction)
            Button(draft.existing == nil ? "Save and Connect" : "Save") { save() }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.problems.isEmpty)
        }
        .padding(.horizontal, AppShellTokens.paddingXL)
        .padding(.vertical, AppShellTokens.paddingL)
    }

    // MARK: Pieces

    private func labeled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func plainField(_ placeholder: String, _ text: Binding<String>) -> some View {
        TextField(placeholder, text: text).textFieldStyle(.plain).databaseField()
    }

    private func option(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).scaledFont(.system(size: 12, weight: .semibold))
            Text(detail).scaledFont(.system(size: 10.5)).foregroundStyle(AppShellTokens.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func choice<Label: View>(selected: Bool, enabled: Bool = true, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1)
                    .fill(selected ? DatabasesStyle.accent.opacity(0.16) : DatabasesStyle.field))
                .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusMedium + 1)
                    .stroke(selected ? DatabasesStyle.accent : DatabasesStyle.fieldStroke, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }

    // MARK: Actions

    /// Connect + `SELECT version()` on a throwaway session.
    private func test() {
        testing = true
        testResult = nil
        let conn = draft.connection
        let typed = draft.password
        let kind = draft.passwordKind
        let connector = store.connector
        Task {
            let started = Date()
            do {
                let password: String? = try await Task.detached {
                    if kind == .keychain, !typed.isEmpty { return typed }
                    return try DatabasePasswords.resolve(conn)
                }.value
                let session = try await connector.connect(conn, password: password)
                let run = try await session.run("SELECT version()", rowLimit: 1)
                await session.close()
                let version = run.statements.first?.rows.first?.first.flatMap { $0 } ?? "PostgreSQL \(session.serverVersion)"
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                testResult = (true, "Connected · \(version.split(separator: ",").first.map(String.init) ?? version) · \(ms) ms")
            } catch {
                testResult = (false, error.localizedDescription)
            }
            testing = false
        }
    }

    private func save() {
        let conn = draft.connection
        let isNew = draft.existing == nil
        if draft.passwordKind == .keychain, !draft.password.isEmpty {
            let password = draft.password
            let label = "\(root.displayTitle) · \(conn.name)"
            Task {
                let ok = await Task.detached { DatabasePasswords.setKeychainPassword(password, connectionID: conn.id, label: label) }.value
                if !ok { saveError = "Couldn't save the password in the Keychain." }
                store.save(conn)
                if isNew { connectNew(conn) }
                if ok { onDone() }
            }
            return
        }
        store.save(conn)
        if isNew { connectNew(conn) }
        onDone()
    }

    private func connectNew(_ conn: DatabaseConnection) {
        workspace.selectedConnectionID = conn.id
        workspace.expanded.insert(DatabaseTree.connectionKey(conn.id))
        store.connect(conn.id)
        if workspace.consoles.isEmpty { workspace.openConsole(connectionID: conn.id) }
    }
}
