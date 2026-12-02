import Foundation
import UniformTypeIdentifiers
#if canImport(OrchestratorCore)
import OrchestratorCore
#endif

/// Attachments: files on entries, any number, sealed in the vault
/// (`VaultDatabase+Attachments`) and synced Mac ↔ iPhone over the Phone
/// link as their own objects. Shared with the iOS target.
///
/// Sync (`syncAttachments`): first every `pending_push` row goes up (a
/// tombstone as `attachment_delete`, a file as its sealed bytes in
/// `VaultAttachmentMeta.chunkSize` chunks), then the hub's changes since
/// `attachments_last_seen_rev` come down, gated like entries: a local
/// pending row is never overwritten, and a hub row applies only when its rev
/// is newer. The high-water mark moves only after a clean pass. Runs after
/// every entry pull, on attachment events, and after a local add / delete.
extension PasswordManagerViewModel {
    // MARK: - Local actions

    /// Attach files to an entry, as many as given. Reading and sealing run
    /// off the main thread; each sealed file is inserted on main, then the
    /// files sync. Returns "name: reason" for every file that couldn't be
    /// attached.
    @discardableResult
    public func addAttachments(_ urls: [URL], to entry: PasswordEntry) async -> [String] {
        guard let key = database.encryptionKey else { return urls.map { "\($0.lastPathComponent): the vault is locked" } }
        var failures: [String] = []
        for url in urls {
            let name = url.lastPathComponent
            do {
                let (sealed, size, mime) = try await Task.detached(priority: .userInitiated) {
                    // Files picked on iOS are security-scoped.
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .contentTypeKey])
                    if values.isDirectory == true { throw VaultError.corruptedData("folders can't be attached") }
                    if let size = values.fileSize, size > VaultDatabase.maxAttachmentBytes {
                        throw VaultError.corruptedData("larger than \(VaultDatabase.maxAttachmentBytes / 1_048_576) MB")
                    }
                    let data = try Data(contentsOf: url)
                    let sealed = try VaultDatabase.sealAttachment(data, vaultKey: key)
                    return (sealed, data.count, values.contentType?.preferredMIMEType ?? "application/octet-stream")
                }.value
                try database.insertAttachment(
                    PasswordAttachment(entryId: entry.id, filename: name, mimeType: mime, size: size),
                    sealed: sealed
                )
            } catch {
                failures.append("\(name): \(error.localizedDescription)")
            }
        }
        do { try loadData() } catch { errorMessage = error.localizedDescription }
        Task { await syncAttachments() }
        return failures
    }

    /// The decrypted bytes of one attachment. Opening runs off main.
    public func attachmentData(_ attachment: PasswordAttachment) async throws -> Data {
        guard let key = database.encryptionKey else { throw VaultError.cryptoError("The vault is locked") }
        let sealed = try database.sealedAttachmentData(id: attachment.id)
        let data = try await Task.detached(priority: .userInitiated) {
            try VaultDatabase.openAttachment(sealed, vaultKey: key)
        }.value
        if let entry = allEntries.first(where: { $0.id == attachment.entryId }) {
            markUsed(entry)
        }
        return data
    }

    /// Save new contents for an attachment (an edit in the viewer). The hub
    /// treats an attachment's bytes as immutable per id, so the new bytes go
    /// in as a fresh attachment (same name, type and creation date, so it
    /// keeps its place in the list) and the old one becomes a tombstone;
    /// both sync as usual. Sealing runs off main. Returns the new attachment.
    @discardableResult
    public func replaceAttachment(_ attachment: PasswordAttachment, with data: Data) async throws -> PasswordAttachment {
        guard let key = database.encryptionKey else { throw VaultError.cryptoError("The vault is locked") }
        guard data.count <= VaultDatabase.maxAttachmentBytes else {
            throw VaultError.corruptedData("larger than \(VaultDatabase.maxAttachmentBytes / 1_048_576) MB")
        }
        let sealed = try await Task.detached(priority: .userInitiated) {
            try VaultDatabase.sealAttachment(data, vaultKey: key)
        }.value
        let replacement = PasswordAttachment(
            entryId: attachment.entryId, filename: attachment.filename, mimeType: attachment.mimeType,
            size: data.count, createdAt: attachment.createdAt)
        try database.insertAttachment(replacement, sealed: sealed)
        try database.deleteAttachment(id: attachment.id)
        do { try loadData() } catch { errorMessage = error.localizedDescription }
        Task { await syncAttachments() }
        return replacement
    }

    /// Decrypt one attachment into `destination` (a path the operator picked).
    public func exportAttachment(_ attachment: PasswordAttachment, to destination: URL) async throws {
        let data = try await attachmentData(attachment)
        try await Task.detached(priority: .userInitiated) {
            try data.write(to: destination, options: [.atomic])
        }.value
    }

    public func deleteAttachment(_ attachment: PasswordAttachment) {
        do {
            try database.deleteAttachment(id: attachment.id)
            try loadData()
        } catch {
            errorMessage = error.localizedDescription
        }
        Task { await syncAttachments() }
    }

    // MARK: - Sync

    public func syncAttachments() async {
        guard let sync, database.encryptionKey != nil, isUnlocked else { return }
        if attachmentSyncRunning {
            attachmentSyncAgain = true
            return
        }
        attachmentSyncRunning = true
        defer { attachmentSyncRunning = false }
        repeat {
            attachmentSyncAgain = false
            await pushPendingAttachments(sync)
            await pullAttachments(sync)
        } while attachmentSyncAgain && isUnlocked
    }

    private func pushPendingAttachments(_ sync: VaultSyncChannel) async {
        let pending = (try? database.attachmentSyncRows(pendingOnly: true)) ?? []
        for row in pending {
            guard isUnlocked else { return }
            do {
                if row.deleted {
                    let result = try await sync.attachmentDelete(id: row.id)
                    try database.markAttachmentPushed(id: row.id, rev: result.rev)
                    continue
                }
                let sealed = try database.sealedAttachmentData(id: row.id)
                let count = VaultAttachmentMeta.chunkCount(sealedSize: sealed.count)
                let meta = VaultAttachmentMeta(
                    id: row.id, entryID: row.entryID, filenameEncrypted: row.filenameEncrypted,
                    mimeType: row.mimeType, size: row.size, sealedSize: sealed.count,
                    chunkCount: count, createdAt: row.createdAt)
                var result = VaultAttachmentPutResult(complete: false, rev: 0)
                for index in 0..<count {
                    let lower = index * VaultAttachmentMeta.chunkSize
                    let upper = min(sealed.count, lower + VaultAttachmentMeta.chunkSize)
                    result = try await sync.attachmentPut(
                        VaultAttachmentPutRequest(meta: meta, index: index, data: sealed.subdata(in: lower..<upper)))
                    if result.complete { break } // the hub already had it whole
                }
                if result.complete {
                    try database.markAttachmentPushed(id: row.id, rev: result.rev)
                }
            } catch let error as LinkError where error.code == "deleted" {
                // Another device deleted it first: a delete is final.
                try? database.purgeAttachment(id: row.id)
                try? loadData()
            } catch {
                // Stays pending; the next sync retries.
                Log.info("syncAttachments: upload of \(row.id) failed, still pending: \(error)")
            }
        }
    }

    private func pullAttachments(_ sync: VaultSyncChannel) async {
        let list: VaultAttachmentListResult
        do {
            list = try await sync.attachmentList(sinceRev: database.attachmentsLastSeenRev)
        } catch {
            return
        }
        var clean = true
        var changed = false
        for meta in list.attachments {
            guard isUnlocked else { return }
            let local = try? database.attachmentSyncRow(id: meta.id)
            if local?.pendingPush == true { continue }
            if let local, meta.rev <= local.rev { continue }
            do {
                if meta.deleted {
                    if local != nil {
                        try database.applyAttachmentTombstone(id: meta.id, rev: meta.rev)
                        changed = true
                    }
                    continue
                }
                var sealed = Data(capacity: meta.sealedSize)
                for index in 0..<meta.chunkCount {
                    sealed.append(try await sync.attachmentGet(id: meta.id, index: index).data)
                }
                guard sealed.count == meta.sealedSize else {
                    throw VaultError.corruptedData("attachment \(meta.id) arrived with \(sealed.count) of \(meta.sealedSize) bytes")
                }
                try database.insertAttachment(
                    PasswordAttachment(id: meta.id, entryId: meta.entryID, filename: "", mimeType: meta.mimeType,
                                       size: meta.size, createdAt: VaultEntryCodec.parseISODate(meta.createdAt) ?? Date()),
                    sealed: sealed, encryptedFilename: meta.filenameEncrypted, rev: meta.rev, pendingPush: false)
                changed = true
            } catch {
                clean = false
                Log.info("syncAttachments: download of \(meta.id) failed, will retry: \(error)")
            }
        }
        if clean { try? database.setAttachmentsLastSeenRev(list.rev) }
        if changed { try? loadData() }
    }
}
