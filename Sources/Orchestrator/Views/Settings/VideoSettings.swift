import SwiftUI
import OrchestratorCore
import OrchestratorUI

/// Settings → Video: the user's own keys for the stock media libraries the
/// video agent searches (`StockMediaKeys`, `tools/stock`). Each key is a
/// Keychain item (`Secrets`), read and written off main; the agent's tools
/// ask the app for them on every search, so a key saved here works at once.
struct VideoSettings: View {
    var body: some View {
        Form {
            Section {
                Text("The video agent searches these free libraries for photos, videos and sounds, proposes what fits and, once you agree, brings the file into the video with its credit. Each library needs your own free key; Openverse works without one, a few searches a day.")
                    .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(StockMediaKeys.libraries) { library in
                StockLibrarySection(library: library)
            }
        }
        .formStyle(.grouped)
    }
}

private struct StockLibrarySection: View {
    let library: StockMediaKeys.Library
    @State private var values: [String: String] = [:]
    @State private var saved: [String: String] = [:]
    @State private var loaded = false
    @State private var revealed = false
    @State private var status: String?
    @State private var email = ""
    @State private var registering = false

    var body: some View {
        Section {
            Text(library.terms)
                .scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(library.fields) { field in
                HStack {
                    Group {
                        if revealed || !field.secret {
                            TextField(field.label, text: binding(field))
                        } else {
                            SecureField(field.label, text: binding(field))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    if field.secret {
                        Button(revealed ? "Hide" : "Show") { revealed.toggle() }.buttonStyle(.borderless)
                    }
                }
            }
            HStack(spacing: 8) {
                Button("Save") { save() }.buttonStyle(.borderedProminent).disabled(!loaded || values == saved)
                Button("Clear") { clear() }.disabled(saved.values.allSatisfy(\.isEmpty) && values.values.allSatisfy(\.isEmpty))
                if library.id != "openverse" {
                    Link("Get a Key", destination: library.signUp)
                }
                Spacer()
                if let status {
                    Text(status).scaledFont(.caption).foregroundStyle(AppShellTokens.secondaryInk)
                }
            }
            if library.id == "openverse" {
                openverseRegistration
            }
        } header: {
            Text("\(library.name): \(library.offers)")
        }
        .task {
            guard !loaded else { return }
            let fields = library.fields
            let read = await Task.detached { () -> [String: String] in
                var out: [String: String] = [:]
                for field in fields { out[field.id] = Secrets.get(field.service) ?? "" }
                return out
            }.value
            values = read
            saved = read
            loaded = true
        }
    }

    /// Openverse registers an app with a POST, not a web form: the app sends
    /// the name, a description and the email the user types here, and stores
    /// the ID and secret it answers with.
    private var openverseRegistration: some View {
        HStack(spacing: 8) {
            TextField("Your email, for Openverse's confirmation", text: $email)
                .textFieldStyle(.roundedBorder)
            Button(registering ? "Registering…" : "Register") { register() }
                .disabled(registering || !email.contains("@"))
        }
    }

    private func binding(_ field: StockMediaKeys.Field) -> Binding<String> {
        Binding(get: { values[field.id] ?? "" }, set: { values[field.id] = $0 })
    }

    private func save() {
        let fields = library.fields, current = values
        Task {
            let ok = await Task.detached {
                fields.allSatisfy { Secrets.set($0.service, value: current[$0.id] ?? "") }
            }.value
            if ok { saved = current }
            status = ok ? "Saved to the Keychain" : "Could not write to the Keychain"
        }
    }

    private func clear() {
        let fields = library.fields
        values = Dictionary(fields.map { ($0.id, "") }, uniquingKeysWith: { a, _ in a })
        Task {
            let ok = await Task.detached { fields.allSatisfy { Secrets.delete($0.service) } }.value
            if ok { saved = values }
            status = ok ? "Removed from the Keychain" : "Could not remove the key"
        }
    }

    private func register() {
        registering = true
        status = nil
        let address = email.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let (id, secret) = try await OpenverseRegistration.register(email: address)
                values["OPENVERSE_CLIENT_ID"] = id
                values["OPENVERSE_CLIENT_SECRET"] = secret
                save()
                status = "Registered: confirm the link Openverse emailed you"
            } catch {
                status = error.localizedDescription
            }
            registering = false
        }
    }
}

/// `POST /v1/auth_tokens/register/` (Openverse's own way to get a client ID).
private enum OpenverseRegistration {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func register(email: String) async throws -> (String, String) {
        var request = URLRequest(url: URL(string: "https://api.openverse.org/v1/auth_tokens/register/")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Orchestrator-video-tools/1.0", forHTTPHeaderField: "User-Agent")
        // The name must be unique across Openverse's apps.
        let name = "Orchestrator video tools \(UUID().uuidString.prefix(8))"
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name,
            "description": "Finds Creative Commons pictures and sounds for videos edited on this Mac.",
            "email": email,
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let id = body["client_id"] as? String, let secret = body["client_secret"] as? String else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let detail = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
            throw Failure(errorDescription: "Openverse refused (\(code)): \(detail)")
        }
        return (id, secret)
    }
}
