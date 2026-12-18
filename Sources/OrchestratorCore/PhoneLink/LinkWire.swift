import Foundation

// The Mac ↔ iPhone link's wire types (see CLAUDE.md here). Linked into the
// iOS target by file reference (`OrchestratoriOS/project.yml`), so keep
// this file platform-agnostic and free of other module imports.

/// One message on the link. Requests carry an `id`; replies echo it in
/// `reply_to` (`type` is `<verb>.result`, or `error` with a `LinkError`
/// payload). Events are unsolicited and have `type: "event"`.
public struct LinkEnvelope: Codable, Equatable, Sendable {
    public var stream: String
    public var type: String
    public var id: String
    /// Raw JSON for the verb-specific payload; the receiver decodes it.
    public var payload: LinkJSON?
    public var replyTo: String?

    public init(stream: String, type: String, id: String, payload: LinkJSON? = nil, replyTo: String? = nil) {
        self.stream = stream
        self.type = type
        self.id = id
        self.payload = payload
        self.replyTo = replyTo
    }

    public enum CodingKeys: String, CodingKey {
        case stream, type, id, payload
        case replyTo = "reply_to"
    }

    public static func newID() -> String { UUID().uuidString.lowercased() }
}

public enum LinkStream {
    /// `kex` (the phone's first message, `LinkKeyExchange.swift`) then
    /// `hello`; a phone from before `kex` starts with `hello`.
    public static let meta = "meta"
    /// `list` / `upsert` / `delete` / `get_salt` / `set_salt`, plus `event`s.
    public static let vault = "vault"
    /// `state` / `report` (phone → Mac), `apply` (Mac → phone).
    public static let alarm = "alarm"
}

/// `meta` verbs.
public enum LinkVerb {
    public static let kex = "kex"
    public static let hello = "hello"
}

/// A failed request. The connection stays open.
public struct LinkError: Codable, Equatable, Error, LocalizedError, Sendable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }

    public static let notConnected = LinkError(code: "not_connected", message: "The Mac isn't reachable.")
    public static let timedOut = LinkError(code: "timed_out", message: "The other device didn't answer in time.")
}

/// Type-erased JSON for `LinkEnvelope.payload`, so one envelope type covers
/// every verb.
public enum LinkJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([LinkJSON])
    case object([String: LinkJSON])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let i = try? c.decode(Int64.self) { self = .int(i); return }
        if let d = try? c.decode(Double.self) { self = .double(d); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([LinkJSON].self) { self = .array(a); return }
        if let o = try? c.decode([String: LinkJSON].self) { self = .object(o); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

extension LinkJSON {
    /// Encode any `Encodable` into the type-erased JSON of an envelope.
    public static func encode<T: Encodable>(_ value: T) throws -> LinkJSON {
        try JSONDecoder().decode(LinkJSON.self, from: JSONEncoder().encode(value))
    }

    /// Decode this payload as `T`; throws when the shape doesn't match.
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }
}

// MARK: - meta

/// The phone's first message on a connection. `proof` is
/// `LinkSecret.helloProof` — it shows the phone holds the secret of the
/// device id it claims (TLS only proves it holds *a* paired secret).
public struct LinkHello: Codable, Equatable, Sendable {
    public var deviceID: String
    public var deviceName: String
    public var proof: String

    public init(deviceID: String, deviceName: String, proof: String) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.proof = proof
    }

    public enum CodingKeys: String, CodingKey {
        case proof
        case deviceID = "device_id"
        case deviceName = "device_name"
    }
}

public struct LinkHelloResult: Codable, Equatable, Sendable {
    public var macID: String
    public var macName: String
    /// Where the phone reaches this Mac away from its Wi-Fi: its address on
    /// the user's tailnet, while Settings → iPhone → Away from home is on and
    /// signed in. Absent otherwise, and from a Mac from before it.
    public var remote: LinkRemoteEndpoint?

    public init(macID: String, macName: String, remote: LinkRemoteEndpoint? = nil) {
        self.macID = macID
        self.macName = macName
        self.remote = remote
    }

    public enum CodingKeys: String, CodingKey {
        case macID = "mac_id"
        case macName = "mac_name"
        case remote
    }
}

/// The Mac's address on the user's tailnet (Tailscale, embedded in both
/// apps: `Sources/OrchestratorTailnet/CLAUDE.md`). The phone dials it through
/// its own embedded node when the Mac isn't on the local network. The link's
/// TLS-PSK and `meta/kex` run inside that tunnel unchanged.
public struct LinkRemoteEndpoint: Codable, Equatable, Sendable {
    /// The Mac's tailnet IPv4 (100.x.y.z), stable while its node keeps its key.
    public var host: String
    public var port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

/// `meta/event` from the Mac when its tailnet address appears, changes or
/// goes (`remote` nil), so a connected phone learns it without reconnecting.
public struct LinkRemoteNotice: Codable, Equatable, Sendable {
    public var remote: LinkRemoteEndpoint?

    public init(remote: LinkRemoteEndpoint?) { self.remote = remote }
}

// MARK: - vault

/// One vault entry as it crosses the link and sits in the Mac's hub store.
/// The sending device encrypts every `*_encrypted` field with the vault key
/// before building this (`VaultEntryCodec`); the hub never sees plaintext.
public struct EncryptedVaultEntry: Codable, Equatable, Sendable {
    public var id: String
    public var groupID: String?
    public var titleEncrypted: String
    public var usernameEncrypted: String?
    public var urlEncrypted: String?
    public var passwordEncrypted: String
    public var notesEncrypted: String?
    public var totpSecretEncrypted: String?
    public var totpPeriod: Int?
    public var totpDigits: Int?
    public var customFieldsJSONEncrypted: String?
    public var rev: Int64
    public var createdAt: String
    public var updatedAt: String
    public var deletedAt: String?

    // MARK: - v2 metadata (optional on the wire)
    //
    // These four fields are user-facing taxonomy, not credential material,
    // so they round-trip in plaintext. Missing values default the same way
    // they do on a freshly-constructed `PasswordEntry`.

    /// Whether the user starred this entry as a favorite.
    public var favorite: Bool?
    /// ISO8601 timestamp of the most recent credential read.
    public var lastUsedAt: String?
    /// Free-form user tags, sent as a plain string array.
    public var tags: [String]?
    /// What the item is (`PasswordEntry.Kind` raw value); nil = a login.
    public var kind: String?

    public init(
        id: String,
        groupID: String? = nil,
        titleEncrypted: String,
        usernameEncrypted: String? = nil,
        urlEncrypted: String? = nil,
        passwordEncrypted: String,
        notesEncrypted: String? = nil,
        totpSecretEncrypted: String? = nil,
        totpPeriod: Int? = nil,
        totpDigits: Int? = nil,
        customFieldsJSONEncrypted: String? = nil,
        rev: Int64,
        createdAt: String,
        updatedAt: String,
        deletedAt: String? = nil,
        favorite: Bool? = nil,
        lastUsedAt: String? = nil,
        tags: [String]? = nil,
        kind: String? = nil
    ) {
        self.id = id
        self.groupID = groupID
        self.titleEncrypted = titleEncrypted
        self.usernameEncrypted = usernameEncrypted
        self.urlEncrypted = urlEncrypted
        self.passwordEncrypted = passwordEncrypted
        self.notesEncrypted = notesEncrypted
        self.totpSecretEncrypted = totpSecretEncrypted
        self.totpPeriod = totpPeriod
        self.totpDigits = totpDigits
        self.customFieldsJSONEncrypted = customFieldsJSONEncrypted
        self.rev = rev
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.favorite = favorite
        self.lastUsedAt = lastUsedAt
        self.tags = tags
        self.kind = kind
    }

    public enum CodingKeys: String, CodingKey {
        case id
        case groupID = "group_id"
        case titleEncrypted = "title_encrypted"
        case usernameEncrypted = "username_encrypted"
        case urlEncrypted = "url_encrypted"
        case passwordEncrypted = "password_encrypted"
        case notesEncrypted = "notes_encrypted"
        case totpSecretEncrypted = "totp_secret_encrypted"
        case totpPeriod = "totp_period"
        case totpDigits = "totp_digits"
        case customFieldsJSONEncrypted = "custom_fields_json_encrypted"
        case rev
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case favorite
        case lastUsedAt = "last_used_at"
        case tags
        case kind
    }
}

public struct VaultListResult: Codable, Equatable, Sendable {
    public var entries: [EncryptedVaultEntry]
    public var rev: Int64

    public init(entries: [EncryptedVaultEntry], rev: Int64) {
        self.entries = entries
        self.rev = rev
    }
}

public struct VaultRevResult: Codable, Equatable, Sendable {
    public var rev: Int64
    public var id: String?

    public init(rev: Int64, id: String? = nil) {
        self.rev = rev
        self.id = id
    }
}

/// A vault's generation-2 key as every device holds it: the random vault
/// key wrapped (AES-256-GCM) by a key the master password derives with
/// Argon2id at these parameters and the vault's salt
/// (`VaultKeyring` in the password manager). Absent on a generation-1 vault,
/// whose key is the Argon2 output itself. The Mac publishes it; a phone
/// whose own key id differs adopts it at its next unlock. Builds that don't
/// know it ignore it.
public struct VaultKeyringInfo: Codable, Equatable, Sendable {
    public var keyID: String
    public var wrappedKey: String
    public var iterations: UInt32
    public var memory: UInt32
    public var parallelism: UInt32

    public init(keyID: String, wrappedKey: String, iterations: UInt32, memory: UInt32, parallelism: UInt32) {
        self.keyID = keyID
        self.wrappedKey = wrappedKey
        self.iterations = iterations
        self.memory = memory
        self.parallelism = parallelism
    }

    public enum CodingKeys: String, CodingKey {
        case keyID = "key_id"
        case wrappedKey = "wrapped_key"
        case iterations, memory, parallelism
    }
}

public struct VaultSaltResult: Codable, Equatable, Sendable {
    public var salt: String
    public var rev: Int64
    /// Empty salt, but the Mac holds a vault it hasn't seeded the hub from
    /// yet (its vault is locked): the phone must wait, never create one.
    public var macVaultPending: Bool?
    /// The vault's generation-2 key; nil for a generation-1 vault.
    public var keyring: VaultKeyringInfo?

    public init(salt: String, rev: Int64, macVaultPending: Bool? = nil, keyring: VaultKeyringInfo? = nil) {
        self.salt = salt
        self.rev = rev
        self.macVaultPending = macVaultPending
        self.keyring = keyring
    }

    public enum CodingKeys: String, CodingKey {
        case salt, rev, keyring
        case macVaultPending = "mac_vault_pending"
    }
}

public struct VaultDeleteRequest: Codable, Equatable, Sendable {
    public var id: String
    public init(id: String) { self.id = id }
}

/// `vault/list`: entries with `rev > since_rev` (all of them when absent).
public struct VaultListRequest: Codable, Equatable, Sendable {
    public var sinceRev: Int64?

    public init(sinceRev: Int64?) {
        self.sinceRev = sinceRev
    }

    public enum CodingKeys: String, CodingKey {
        case sinceRev = "since_rev"
    }
}

/// `vault/set_salt`. `base_rev` lifts the hub's rev counter to at least that
/// value, so a vault seeded from a device that already holds revs from an
/// earlier sync numbers every new row above them (see `VaultHubStore`).
///
/// `keyring` replaces the hub's published key (nil clears it: the vault is
/// generation 1 again). The hub backs its store up before the key changes.
public struct VaultSetSaltRequest: Codable, Equatable, Sendable {
    public var salt: String
    public var baseRev: Int64?
    public var keyring: VaultKeyringInfo?

    public init(salt: String, baseRev: Int64? = nil, keyring: VaultKeyringInfo? = nil) {
        self.salt = salt
        self.baseRev = baseRev
        self.keyring = keyring
    }

    public enum CodingKeys: String, CodingKey {
        case salt, keyring
        case baseRev = "base_rev"
    }
}

// MARK: - vault attachments

/// One attachment (a file on an entry) as the hub lists it. The bytes travel
/// separately in chunks (`attachment_put` / `attachment_get`), already sealed
/// by the device that attached the file (AES-GCM under a key derived from
/// the vault key); the file name is encrypted with the vault's field cipher.
/// Attachments are immutable: a file is added or deleted, never edited.
public struct VaultAttachmentMeta: Codable, Equatable, Sendable {
    public var id: String
    public var entryID: String
    public var filenameEncrypted: String
    public var mimeType: String
    /// Plaintext size in bytes.
    public var size: Int
    /// Sealed size in bytes (what the chunks add up to).
    public var sealedSize: Int
    public var chunkCount: Int
    public var createdAt: String
    public var rev: Int64
    public var deleted: Bool

    public init(id: String, entryID: String, filenameEncrypted: String, mimeType: String, size: Int,
                sealedSize: Int, chunkCount: Int, createdAt: String, rev: Int64 = 0, deleted: Bool = false) {
        self.id = id
        self.entryID = entryID
        self.filenameEncrypted = filenameEncrypted
        self.mimeType = mimeType
        self.size = size
        self.sealedSize = sealedSize
        self.chunkCount = chunkCount
        self.createdAt = createdAt
        self.rev = rev
        self.deleted = deleted
    }

    public enum CodingKeys: String, CodingKey {
        case id, size, rev, deleted
        case entryID = "entry_id"
        case filenameEncrypted = "filename_encrypted"
        case mimeType = "mime_type"
        case sealedSize = "sealed_size"
        case chunkCount = "chunk_count"
        case createdAt = "created_at"
    }

    /// Raw bytes per chunk. Base64 in JSON keeps a chunk frame near 2.7 MB,
    /// far under the link's 16 MiB frame cap.
    public static let chunkSize = 2 * 1024 * 1024

    public static func chunkCount(sealedSize: Int) -> Int {
        max(1, (sealedSize + chunkSize - 1) / chunkSize)
    }
}

/// `vault/attachment_list`: attachments (tombstones included) with
/// `rev > since_rev`. Only fully uploaded files are listed.
public struct VaultAttachmentListResult: Codable, Equatable, Sendable {
    public var attachments: [VaultAttachmentMeta]
    public var rev: Int64

    public init(attachments: [VaultAttachmentMeta], rev: Int64) {
        self.attachments = attachments
        self.rev = rev
    }
}

/// `vault/attachment_put`: one chunk of an upload. Chunk 0 (re)starts the
/// upload; the last chunk completes it, which mints the rev and announces
/// `attachment_updated`. Putting a file the hub already holds whole is a
/// no-op that returns its rev.
public struct VaultAttachmentPutRequest: Codable, Equatable, Sendable {
    public var meta: VaultAttachmentMeta
    public var index: Int
    public var data: Data

    public init(meta: VaultAttachmentMeta, index: Int, data: Data) {
        self.meta = meta
        self.index = index
        self.data = data
    }
}

public struct VaultAttachmentPutResult: Codable, Equatable, Sendable {
    /// True once every chunk is in; `rev` is then the file's rev.
    public var complete: Bool
    public var rev: Int64

    public init(complete: Bool, rev: Int64) {
        self.complete = complete
        self.rev = rev
    }
}

/// `vault/attachment_get`: one chunk of a fully uploaded file.
public struct VaultAttachmentGetRequest: Codable, Equatable, Sendable {
    public var id: String
    public var index: Int

    public init(id: String, index: Int) {
        self.id = id
        self.index = index
    }
}

public struct VaultAttachmentChunk: Codable, Equatable, Sendable {
    public var data: Data

    public init(data: Data) {
        self.data = data
    }
}

/// `vault/event` payloads, sent to every other device after a change.
public enum VaultEvent: Equatable, Sendable {
    case entryUpdated(id: String, rev: Int64)
    case entryDeleted(id: String, rev: Int64)
    case saltUpdated(rev: Int64)
    case attachmentUpdated(id: String, rev: Int64)
    case attachmentDeleted(id: String, rev: Int64)
    case unknown(kind: String)

    public static func decode(_ payload: LinkJSON) -> VaultEvent? {
        guard case .object(let obj) = payload, case .string(let kind) = obj["kind"] ?? .null else {
            return nil
        }
        let id: String? = {
            if case .string(let s) = obj["id"] ?? .null { return s }
            return nil
        }()
        let rev: Int64? = {
            if case .int(let i) = obj["rev"] ?? .null { return i }
            if case .double(let d) = obj["rev"] ?? .null { return Int64(d) }
            return nil
        }()
        switch kind {
        case "entry_updated":
            guard let id, let rev else { return .unknown(kind: kind) }
            return .entryUpdated(id: id, rev: rev)
        case "entry_deleted":
            guard let id, let rev else { return .unknown(kind: kind) }
            return .entryDeleted(id: id, rev: rev)
        case "attachment_updated":
            guard let id, let rev else { return .unknown(kind: kind) }
            return .attachmentUpdated(id: id, rev: rev)
        case "attachment_deleted":
            guard let id, let rev else { return .unknown(kind: kind) }
            return .attachmentDeleted(id: id, rev: rev)
        case "salt_updated":
            guard let rev else { return .unknown(kind: kind) }
            return .saltUpdated(rev: rev)
        default:
            return .unknown(kind: kind)
        }
    }

    public var payload: LinkJSON {
        switch self {
        case .entryUpdated(let id, let rev):
            return .object(["kind": .string("entry_updated"), "id": .string(id), "rev": .int(rev)])
        case .entryDeleted(let id, let rev):
            return .object(["kind": .string("entry_deleted"), "id": .string(id), "rev": .int(rev)])
        case .saltUpdated(let rev):
            return .object(["kind": .string("salt_updated"), "rev": .int(rev)])
        case .attachmentUpdated(let id, let rev):
            return .object(["kind": .string("attachment_updated"), "id": .string(id), "rev": .int(rev)])
        case .attachmentDeleted(let id, let rev):
            return .object(["kind": .string("attachment_deleted"), "id": .string(id), "rev": .int(rev)])
        case .unknown(let kind):
            return .object(["kind": .string(kind)])
        }
    }
}
