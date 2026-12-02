import Foundation
import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// Imports password entries from KeePassXC CSV exports
/// Expected header: "Group","Title","Username","Password","URL","Notes","TOTP","Icon","Last Modified","Created"
struct CSVImporter {

    /// Import entries from a CSV file to the vault database
    /// - Parameters:
    ///   - csvURL: URL of the source CSV file
    ///   - database: The target vault database (must be unlocked)
    /// - Returns: Number of entries imported
    static func importCSV(
        from csvURL: URL,
        to database: VaultDatabase
    ) throws -> Int {
        let content = try String(contentsOf: csvURL, encoding: .utf8)
        let rows = parseCSV(content)

        guard rows.count > 1 else {
            throw VaultError.migrationError("CSV file is empty or has no data rows")
        }

        // Build column index map from header (allows flexibility in column order)
        let header = rows[0]
        var columnIndex: [String: Int] = [:]
        for (index, col) in header.enumerated() {
            columnIndex[col] = index
        }

        // Check required columns exist
        for required in ["Title", "Username", "Password"] {
            guard columnIndex[required] != nil else {
                throw VaultError.migrationError("Missing required column: \(required)")
            }
        }

        var entriesImported = 0

        // Process data rows
        for rowIndex in 1..<rows.count {
            let row = rows[rowIndex]

            // Skip empty rows
            if row.isEmpty || (row.count == 1 && row[0].isEmpty) {
                continue
            }

            // Get values with safe indexing
            func getValue(_ column: String) -> String {
                guard let idx = columnIndex[column], idx < row.count else { return "" }
                return row[idx]
            }

            let title = getValue("Title")
            let username = getValue("Username")
            let password = getValue("Password")
            let url = getValue("URL")
            let notes = getValue("Notes")
            let totpRaw = getValue("TOTP")
            let lastModifiedStr = getValue("Last Modified")
            let createdStr = getValue("Created")

            // Parse dates
            let createdAt = parseDate(createdStr) ?? Date()
            let modifiedAt = parseDate(lastModifiedStr) ?? Date()

            // Parse TOTP
            let (totpSecret, totpPeriod, totpDigits) = parseTOTP(totpRaw)

            // Create entry. Secret fields are sealed before they touch the model.
            let seal: (String?) -> String? = { plain in
                guard let plain, !plain.isEmpty, let key = database.encryptionKey else { return nil }
                return VaultDatabase.encryptField(plain, key: key)
            }
            let entry = PasswordEntry(
                title: title,
                username: username,
                passwordSealed: seal(password),
                url: url,
                notesSealed: seal(notes),
                totpSecretSealed: seal(totpSecret),
                totpPeriod: totpPeriod,
                totpDigits: totpDigits,
                createdAt: createdAt,
                modifiedAt: modifiedAt
            )

            try database.saveEntry(entry)
            entriesImported += 1
        }

        return entriesImported
    }

    /// Parse CSV content into rows of columns
    private static func parseCSV(_ content: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let chars = Array(content)
        var i = 0

        while i < chars.count {
            let char = chars[i]

            if inQuotes {
                if char == "\"" {
                    // Check for escaped quote
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(char)
                }
            } else {
                if char == "\"" {
                    inQuotes = true
                } else if char == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if char == "\n" || char == "\r" {
                    // Handle \r\n
                    if char == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
                        i += 1
                    }
                    currentRow.append(currentField)
                    if !currentRow.isEmpty {
                        rows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(char)
                }
            }

            i += 1
        }

        // Don't forget the last field/row
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }

        return rows
    }

    /// Parse TOTP from otpauth:// URI or raw secret
    /// Returns (secret, period, digits)
    private static func parseTOTP(_ raw: String) -> (String?, Int, Int) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)

        if trimmed.isEmpty {
            return (nil, 30, 6)
        }

        // Check for otpauth:// URI format
        if trimmed.lowercased().hasPrefix("otpauth://totp/") {
            guard let url = URL(string: trimmed),
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                // Fallback: treat as raw secret
                return (trimmed, 30, 6)
            }

            var secret: String?
            var period = 30
            var digits = 6

            for item in components.queryItems ?? [] {
                switch item.name.lowercased() {
                case "secret":
                    secret = item.value
                case "period":
                    if let val = item.value, let p = Int(val) {
                        period = p
                    }
                case "digits":
                    if let val = item.value, let d = Int(val) {
                        digits = d
                    }
                default:
                    break
                }
            }

            return (secret, period, digits)
        }

        // Raw secret
        return (trimmed, 30, 6)
    }

    /// Try parsing a date string using multiple common formats
    private static func parseDate(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }

        // Try ISO8601 with fractional seconds
        let iso8601Frac = ISO8601DateFormatter()
        iso8601Frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso8601Frac.date(from: trimmed) {
            return date
        }

        // Try ISO8601 without fractional seconds
        let iso8601 = ISO8601DateFormatter()
        iso8601.formatOptions = [.withInternetDateTime]
        if let date = iso8601.date(from: trimmed) {
            return date
        }

        // Try KeePassXC format: "2024-01-15T10:30:00"
        let kpFormatter = DateFormatter()
        kpFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        kpFormatter.timeZone = TimeZone.current
        if let date = kpFormatter.date(from: trimmed) {
            return date
        }

        // Try common date format: "2024-01-15 10:30:00"
        let commonFormatter = DateFormatter()
        commonFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        commonFormatter.timeZone = TimeZone.current
        if let date = commonFormatter.date(from: trimmed) {
            return date
        }

        return nil
    }
}

// MARK: - CSV Import View

#if os(macOS)
/// macOS-only sheet for importing entries from a KeePassXC CSV export.
/// Uses plain SwiftUI defaults — Orchestrator does not ship SecondMe's
/// `Theme.swift` (`AppFont`, `Color.success`, etc).
public struct CSVImportView: View {
    @ObservedObject var viewModel: PasswordManagerViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedURL: URL?
    @State private var isImporting = false
    @State private var result: ImportResult?

    enum ImportResult {
        case success(Int)
        case failure(String)
    }

    public init(viewModel: PasswordManagerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Image(systemName: "tablecells")
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                Text("Import from CSV")
                    .font(.title2)
                Text("Import entries from a KeePassXC CSV export")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Expected CSV format:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Group, Title, Username, Password, URL, Notes, TOTP, Icon, Last Modified, Created")
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .padding(8)
                    .background(.quaternary, in: Rectangle())
                    .cornerRadius(4)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("CSV File")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    if let url = selectedURL {
                        Text(url.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("No file selected")
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button("Browse...") { selectFile() }
                }
                .padding(8)
                .background(.quaternary, in: Rectangle())
                .cornerRadius(6)
            }

            if let result = result {
                HStack {
                    switch result {
                    case .success(let count):
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Imported \(count) entries").foregroundStyle(.green)
                    case .failure(let message):
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                        Text(message).foregroundStyle(.red)
                    }
                }
                .font(.callout)
            }

            if isImporting {
                ProgressView().controlSize(.small)
            }

            Spacer()

            HStack {
                if case .success = result {
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Cancel") { dismiss() }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button("Import") { performImport() }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedURL == nil || isImporting)
                }
            }
        }
        .padding()
        .frame(width: 450, height: 400)
    }

    private func selectFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .init(filenameExtension: "csv") ?? .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            selectedURL = panel.url
            result = nil
        }
    }

    private func performImport() {
        guard let url = selectedURL else { return }
        isImporting = true
        result = nil

        Task {
            do {
                let count = try await viewModel.importCSV(from: url)
                await MainActor.run {
                    result = .success(count)
                    isImporting = false
                }
            } catch {
                await MainActor.run {
                    result = .failure(error.localizedDescription)
                    isImporting = false
                }
            }
        }
    }
}
#endif
