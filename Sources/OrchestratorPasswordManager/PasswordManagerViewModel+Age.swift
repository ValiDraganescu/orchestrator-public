import CryptoKit
import Foundation

/// A file decrypted into memory for the in-app viewer: never written to
/// disk unless the operator saves it. Held on the view model so it lives
/// until Close (or lock) wherever the operator navigates meanwhile.
public struct AgeOpenedFile: Identifiable {
    public let id = UUID()
    /// The decrypted file's name (the `.age` name without `.age`).
    public let filename: String
    /// Where the encrypted file is.
    public let source: URL
    public let data: Data
    /// The key name that opened it, or "passphrase".
    public let openedWith: String
}

/// The age tools (`Age`, `AgeKeys`): key pairs and saved recipients are
/// vault items (`PasswordEntry.Kind.ageIdentity` / `.ageRecipient`), so they
/// sync with the iPhone like entries do. A key pair's secret is sealed
/// like a password and opened only for the one operation that needs it
/// (decrypting a file, reveal, copy, export).
extension PasswordManagerViewModel {
    /// Files at most this large open in the viewer; bigger ones are saved.
    public static let ageViewerMaxBytes = 512 * 1024 * 1024

    /// scrypt work factor for passphrase files: age's own default (about
    /// a second in a release build). Tests lower it.
    nonisolated(unsafe) static var agePassphraseLogN = 18

    // MARK: - Keys and recipients

    /// Generate a key pair named `name`: post-quantum (ML-KEM-768 +
    /// X25519, `age1pq1…`) unless `postQuantum` is false (X25519, `age1…`).
    @discardableResult
    public func createAgeKey(name: String, postQuantum: Bool = true) -> PasswordEntry? {
        let pair: AgeKeys.KeyPair
        if postQuantum {
            guard let generated = try? AgeKeys.generatePostQuantum() else { return nil }
            pair = generated
        } else {
            pair = AgeKeys.generate()
        }
        return addAgeIdentity(name: name, pair: pair)
    }

    /// Import the identities of an `age-keygen` key file. Keys already in
    /// the vault (same public key) are skipped. Returns how many were added.
    @discardableResult
    public func importAgeKeyFile(_ text: String, name: String) -> Int {
        let existing = Set(ageIdentities.map(\.username))
        let pairs = AgeKeys.parseKeyFile(text).filter { !existing.contains($0.recipient) }
        for (index, pair) in pairs.enumerated() {
            addAgeIdentity(name: pairs.count == 1 ? name : "\(name) \(index + 1)", pair: pair)
        }
        return pairs.count
    }

    @discardableResult
    private func addAgeIdentity(name: String, pair: AgeKeys.KeyPair) -> PasswordEntry? {
        guard let sealed = seal(pair.identity) else { return nil }
        let entry = PasswordEntry(kind: .ageIdentity, title: Self.cleanName(name, fallback: "age key"),
                                  username: pair.recipient, passwordSealed: sealed)
        saveEntry(entry)
        return entry
    }

    public enum AgeRecipientError: LocalizedError {
        case notAPublicKey
        case alreadySaved(String)
        public var errorDescription: String? {
            switch self {
            case .notAPublicKey: return "That isn't an age public key (age1\u{2026} or age1pq1\u{2026})."
            case .alreadySaved(let name): return "That key is already saved as \u{201C}\(name)\u{201D}."
            }
        }
    }

    /// Save someone's public key under a name.
    @discardableResult
    public func addAgeRecipient(name: String, publicKey: String) throws -> PasswordEntry {
        let key = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AgeKeys.isRecipient(key) else { throw AgeRecipientError.notAPublicKey }
        if let existing = ageRecipients.first(where: { $0.username == key }) {
            throw AgeRecipientError.alreadySaved(existing.title)
        }
        let entry = PasswordEntry(kind: .ageRecipient, title: Self.cleanName(name, fallback: "recipient"), username: key)
        saveEntry(entry)
        return entry
    }

    public func renameAgeItem(_ entry: PasswordEntry, to name: String) {
        let clean = Self.cleanName(name, fallback: entry.title)
        guard clean != entry.title else { return }
        entry.title = clean
        saveEntry(entry)
    }

    /// The `age-keygen` key file for a key pair (decrypts its secret).
    public func ageKeyFile(_ identity: PasswordEntry) -> String? {
        let secret = reveal(.password, of: identity)
        guard !secret.isEmpty else { return nil }
        return AgeKeys.keyFile(identity: secret, recipient: identity.username, created: identity.createdAt)
    }

    private static func cleanName(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    // MARK: - Encrypt

    /// Encrypt `source` into `destination` for `recipients` (age public
    /// keys) or a passphrase. Streams, so any size; runs off the main
    /// thread. A failure leaves no partial file.
    public func ageEncrypt(_ source: URL, to destination: URL, recipients: [String], passphrase: String?, armor: Bool) async throws {
        var list: [Age.Recipient] = []
        if let passphrase, !passphrase.isEmpty {
            list = [.passphrase(passphrase, logN: Self.agePassphraseLogN)]
        } else {
            for text in recipients {
                guard let key = AgeKeys.recipient(from: text) else { throw AgeRecipientError.notAPublicKey }
                list.append(key)
            }
        }
        let recipientsList = list
        try await Task.detached(priority: .userInitiated) {
            try Self.writeAtomically(destination) { output in
                let handle = try FileHandle(forReadingFrom: source)
                defer { try? handle.close() }
                try Age.encrypt(from: AgeFileInput(handle), to: &output, recipients: recipientsList, armor: armor)
            }
        }.value
    }

    // MARK: - Decrypt

    /// How a file opens: passphrase or keys. Throws when it isn't age.
    public func ageInspect(_ source: URL) async throws -> Age.HeaderInfo {
        try await Task.detached(priority: .userInitiated) {
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            return try Age.inspect(AgeFileInput(handle))
        }.value
    }

    /// Decrypt into memory for the viewer and keep it open
    /// (`ageOpenFile`) until `closeAgeFile()` or lock. `keys` are the key
    /// pairs to try (all of them when empty); `passphrase` for a
    /// passphrase file.
    public func ageOpen(_ source: URL, keys: [PasswordEntry], passphrase: String?) async throws {
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= Self.ageViewerMaxBytes else {
            throw VaultError.corruptedData("too large to view in the app (over \(Self.ageViewerMaxBytes / 1_048_576) MB); save it instead")
        }
        let (identities, names) = openAgeIdentities(keys: keys, passphrase: passphrase)
        let (data, index) = try await Task.detached(priority: .userInitiated) { () -> (Data, Int) in
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            return try Self.decryptTryingEach(identities) { identity in
                try handle.seek(toOffset: 0)
                var output = AgeDataOutput()
                try Age.decrypt(from: AgeFileInput(handle), to: &output, identities: [identity])
                return output.data
            }
        }.value
        ageOpenFile = AgeOpenedFile(filename: Self.decryptedName(source), source: source, data: data, openedWith: names[index])
    }

    /// Decrypt `source` straight into `destination` (streamed; no partial
    /// file on failure). Returns the name of what opened it.
    @discardableResult
    public func ageDecrypt(_ source: URL, to destination: URL, keys: [PasswordEntry], passphrase: String?) async throws -> String {
        let (identities, names) = openAgeIdentities(keys: keys, passphrase: passphrase)
        let index = try await Task.detached(priority: .userInitiated) { () -> Int in
            try Self.decryptTryingEach(identities) { identity in
                try Self.writeAtomically(destination) { output in
                    let handle = try FileHandle(forReadingFrom: source)
                    defer { try? handle.close() }
                    try Age.decrypt(from: AgeFileInput(handle), to: &output, identities: [identity])
                }
            }.1
        }.value
        return names[index]
    }

    /// Save the open file's bytes to `destination` (the operator's choice).
    public func saveAgeOpenFile(to destination: URL) async throws {
        guard let file = ageOpenFile else { return }
        let data = file.data
        try await Task.detached(priority: .userInitiated) {
            try data.write(to: destination, options: [.atomic])
        }.value
    }

    public func closeAgeFile() {
        ageOpenFile = nil
    }

    /// The plaintext name for an encrypted file: "x.pdf.age" → "x.pdf".
    public nonisolated static func decryptedName(_ source: URL) -> String {
        let name = source.lastPathComponent
        for suffix in [".age", ".AGE"] where name.hasSuffix(suffix) && name.count > suffix.count {
            return String(name.dropLast(suffix.count))
        }
        return name + ".decrypted"
    }

    /// The identities to try, opened from the vault now (on main), with
    /// the name each reports as.
    private func openAgeIdentities(keys: [PasswordEntry], passphrase: String?) -> ([Age.Identity], [String]) {
        if let passphrase, !passphrase.isEmpty {
            return ([.passphrase(passphrase)], ["passphrase"])
        }
        var identities: [Age.Identity] = []
        var names: [String] = []
        for entry in keys.isEmpty ? ageIdentities : keys {
            guard let key = AgeKeys.identity(from: reveal(.password, of: entry)) else { continue }
            identities.append(key)
            names.append(entry.title)
        }
        return (identities, names)
    }

    /// Run `attempt` per identity until one opens the file; "no matching
    /// key" moves on, any other error stops (a corrupted file won't open
    /// with another key either).
    nonisolated static func decryptTryingEach<T>(_ identities: [Age.Identity], _ attempt: (Age.Identity) throws -> T) throws -> (T, Int) {
        guard !identities.isEmpty else { throw Age.AgeError.noMatchingKey }
        for (index, identity) in identities.enumerated() {
            do {
                return (try attempt(identity), index)
            } catch Age.AgeError.noMatchingKey {
                continue
            }
        }
        throw Age.AgeError.noMatchingKey
    }

    /// Write through a temporary file beside `destination`, moved into
    /// place only when `body` succeeds.
    nonisolated static func writeAtomically(_ destination: URL, _ body: (inout AgeFileOutput) throws -> Void) throws {
        let temp = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString.prefix(8)).partial")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: destination.path])
        }
        do {
            let handle = try FileHandle(forWritingTo: temp)
            var output = AgeFileOutput(handle)
            do {
                try body(&output)
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }
}
