import Foundation

/// A file attached to an **Entry** (SSH key, recovery PDF, scanned ID).
/// Metadata only: the bytes stay sealed in `password_attachments.encrypted_data`
/// and are opened only to view one in memory (`attachmentData`) or download it (`exportAttachment`).
/// The file name is encrypted at rest too; size and type are not.
public struct PasswordAttachment: Identifiable, Hashable, Sendable {
    public let id: String
    public let entryId: String
    public var filename: String
    public var mimeType: String
    /// Plaintext size in bytes.
    public var size: Int
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        entryId: String,
        filename: String,
        mimeType: String = "application/octet-stream",
        size: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.entryId = entryId
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
        self.createdAt = createdAt
    }
}
