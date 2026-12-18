import Foundation

/// What `PasswordManagerViewModel` syncs through: the Mac's hub store
/// in-process (`PhoneLinkHub.vaultChannel`) or the Mac over the network
/// from the phone (`LinkClient`). Same verbs, same rev semantics
/// (server-wins by rev, `VaultHubStore`).
public protocol VaultSyncChannel: AnyObject, Sendable {
    func vaultList(sinceRev: Int64?) async throws -> VaultListResult
    func vaultUpsert(_ entry: EncryptedVaultEntry) async throws -> VaultRevResult
    func vaultDelete(id: String) async throws -> VaultRevResult
    func getSalt() async throws -> VaultSaltResult
    /// Set the vault's salt and its published generation-2 key (nil: a
    /// generation-1 vault). Sends `salt_updated` to the other devices.
    func setSalt(_ salt: String, baseRev: Int64?, keyring: VaultKeyringInfo?) async throws -> VaultRevResult
    /// Attachments (files on entries), same rev counter and semantics.
    func attachmentList(sinceRev: Int64?) async throws -> VaultAttachmentListResult
    func attachmentPut(_ chunk: VaultAttachmentPutRequest) async throws -> VaultAttachmentPutResult
    func attachmentGet(id: String, index: Int) async throws -> VaultAttachmentChunk
    func attachmentDelete(id: String) async throws -> VaultRevResult
    /// Changes another device made. Single consumer (the view model).
    var vaultEvents: AsyncStream<VaultEvent> { get }
    /// True only for the hub's owner (the Mac): an empty hub is filled from
    /// its vault. A phone finding the hub empty waits for the Mac — seeding
    /// from the phone would leave the Mac's never-synced rows out.
    var seedsEmptyHub: Bool { get }
}

/// An unbounded single-consumer stream fed from any isolation domain.
public final class LinkEventStream<Element: Sendable>: @unchecked Sendable {
    public let stream: AsyncStream<Element>
    private let continuation: AsyncStream<Element>.Continuation

    public init() {
        var c: AsyncStream<Element>.Continuation!
        self.stream = AsyncStream<Element> { c = $0 }
        self.continuation = c
    }

    public func yield(_ element: Element) {
        continuation.yield(element)
    }
}
