import Foundation

/// A delimited text file as a table, for the file viewer's CSV preview.
///
/// RFC 4180 with the usual leniencies: fields may be quoted (`""` is a
/// quote inside one), quoted fields may span lines, rows may be ragged
/// (the table is as wide as its widest row), and `\n`, `\r\n` and `\r` all
/// end a row. The first row is the header. Each row keeps the 1-based
/// source line it starts on, so the preview can follow the editor and jump
/// back to it.
public struct CSVTable: Equatable, Sendable {
    public var header: [String]
    public var rows: [[String]]
    /// The source line each row starts on (1-based), parallel to `rows`.
    public var rowLines: [Int]
    /// Where each row starts in the source, in UTF-8 bytes, parallel to
    /// `rows` (for editing a cell in place).
    public var rowOffsets: [Int]
    public var delimiter: Character
    /// The widest row's field count (the header included).
    public var columnCount: Int

    /// Parses `text`, splitting on `delimiter`, or on the one `sniff` picks
    /// when nil.
    public static func parse(_ text: String, delimiter: Character? = nil) -> CSVTable {
        let delimiter = delimiter ?? sniff(text)
        let separator = delimiter.asciiValue ?? UInt8(ascii: ",")
        var records: [[String]] = []
        var lines: [Int] = []
        var record: [String] = []
        var field: [UInt8] = []
        var quoted = false
        var fieldWasQuoted = false
        var line = 1
        var recordLine = 1
        var recordOffset = 0
        var offsets: [Int] = []
        var atRecordStart = true

        let utf8 = Array(text.utf8)
        // A BOM isn't part of the first header.
        let bom = utf8.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0

        func endField() {
            record.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
            fieldWasQuoted = false
        }
        func endRecord() {
            endField()
            records.append(record)
            lines.append(recordLine)
            offsets.append(recordOffset)
            record = []
            atRecordStart = true
        }

        var i = bom
        let count = utf8.count
        while i < count {
            let byte = utf8[i]
            if atRecordStart {
                atRecordStart = false
                recordLine = line
                recordOffset = i
            }
            if quoted {
                if byte == UInt8(ascii: "\"") {
                    if i + 1 < count, utf8[i + 1] == UInt8(ascii: "\"") {
                        field.append(byte)
                        i += 1
                    } else {
                        quoted = false
                    }
                } else {
                    if byte == UInt8(ascii: "\n") || (byte == UInt8(ascii: "\r") && !(i + 1 < count && utf8[i + 1] == UInt8(ascii: "\n"))) {
                        line += 1
                    }
                    field.append(byte)
                }
            } else if byte == separator {
                endField()
            } else if byte == UInt8(ascii: "\"") && field.isEmpty && !fieldWasQuoted {
                quoted = true
                fieldWasQuoted = true
            } else if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") {
                if byte == UInt8(ascii: "\r"), i + 1 < count, utf8[i + 1] == UInt8(ascii: "\n") { i += 1 }
                line += 1
                endRecord()
            } else {
                field.append(byte)
            }
            i += 1
        }
        // A last row without a trailing newline.
        if !atRecordStart || !field.isEmpty || !record.isEmpty { endRecord() }

        let header = records.first ?? []
        let rows = Array(records.dropFirst())
        let width = records.map(\.count).max() ?? 0
        return CSVTable(header: header, rows: rows, rowLines: Array(lines.dropFirst()), rowOffsets: Array(offsets.dropFirst()),
                        delimiter: delimiter, columnCount: width)
    }

    /// `.tsv`-style content splits on tabs; otherwise the candidate that
    /// appears most consistently across the first lines (outside quotes)
    /// wins: comma, semicolon, tab, pipe. Comma when nothing stands out.
    public static func sniff(_ text: String) -> Character {
        let candidates: [Character] = [",", ";", "\t", "|"]
        let sample = text.prefix(16_384)
        var lines: [[Character: Int]] = []
        var counts: [Character: Int] = [:]
        var quoted = false
        for ch in sample {
            if ch == "\"" { quoted.toggle(); continue }
            if quoted { continue }
            if ch == "\n" || ch == "\r\n" || ch == "\r" {
                lines.append(counts)
                counts = [:]
                if lines.count == 20 { break }
            } else if candidates.contains(ch) {
                counts[ch, default: 0] += 1
            }
        }
        if !counts.isEmpty { lines.append(counts) }
        var best: (Character, Int) = (",", 0)
        for candidate in candidates {
            let perLine = lines.map { $0[candidate] ?? 0 }
            guard let first = perLine.first, first > 0 else { continue }
            // Lines that agree with the first, weighted by how many fields.
            let agreeing = perLine.filter { $0 == first }.count
            let score = agreeing * 1000 + first
            if score > best.1 { best = (candidate, score) }
        }
        return best.0
    }

    /// The delimiter a path's extension implies: tab for `.tsv` / `.tab`,
    /// else nil (sniff it).
    public static func delimiter(forPath path: String) -> Character? {
        switch (path as NSString).pathExtension.lowercased() {
        case "tsv", "tab": return "\t"
        case "psv": return "|"
        default: return nil
        }
    }

    /// The cell at `row`, `column`; empty past a short row's end.
    public func value(row: Int, column: Int) -> String {
        let cells = rows[row]
        return column < cells.count ? cells[column] : ""
    }

    /// Whether every non-empty value in `column` reads as a number (it
    /// sorts numerically and aligns right).
    public func isNumeric(column: Int) -> Bool {
        var seen = false
        for row in rows.indices {
            let value = self.value(row: row, column: column).trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            guard Double(value) != nil else { return false }
            seen = true
        }
        return seen
    }

    /// `text` with one cell of a data row replaced, everything else byte for
    /// byte as it was: the field is re-quoted only if the new value needs
    /// it (or the old one was quoted), and a row too short for `column` is
    /// padded with empty fields. Nil when the row no longer starts where
    /// this table says (the text moved on since it was parsed).
    public func replacingCell(row: Int, column: Int, with value: String, in text: String) -> String? {
        let utf8 = Array(text.utf8)
        guard let span = fieldSpan(row: row, column: column, in: utf8) else { return nil }
        return splice(utf8, span.start, span.end, span.prefix + Self.encode(value, delimiter: delimiter, force: span.wasQuoted))
    }

    /// `text` with several cells replaced in one pass (Replace All), each
    /// as `replacingCell` would. Nil when any row moved on.
    public func replacingCells(_ edits: [(row: Int, column: Int, value: String)], in text: String) -> String? {
        let utf8 = Array(text.utf8)
        var spans: [(start: Int, end: Int, replacement: [UInt8])] = []
        for edit in edits {
            guard let span = fieldSpan(row: edit.row, column: edit.column, in: utf8) else { return nil }
            let field = span.prefix + Self.encode(edit.value, delimiter: delimiter, force: span.wasQuoted)
            spans.append((span.start, span.end, Array(field.utf8)))
        }
        spans.sort { $0.start < $1.start }
        // Two cells padded onto the same short row land on one spot: one
        // at a time, last column first, so each pads from the other.
        if zip(spans, spans.dropFirst()).contains(where: { $0.start == $1.start || $0.end > $1.start }) {
            var out = text
            for edit in edits.sorted(by: { ($0.row, $0.column) > ($1.row, $1.column) }) {
                guard let next = replacingCell(row: edit.row, column: edit.column, with: edit.value, in: out) else { return nil }
                out = next
            }
            return out
        }
        var out: [UInt8] = []
        out.reserveCapacity(utf8.count)
        var cursor = 0
        for span in spans {
            out += utf8[cursor..<span.start]
            out += span.replacement
            cursor = span.end
        }
        out += utf8[cursor...]
        return String(decoding: out, as: UTF8.self)
    }

    /// Where a field sits in the source, in UTF-8 bytes. A field past a
    /// short row's end is the empty span at the row's end, with the
    /// delimiters that pad it out as `prefix`.
    private func fieldSpan(row: Int, column: Int, in utf8: [UInt8]) -> (start: Int, end: Int, wasQuoted: Bool, prefix: String)? {
        guard row < rowOffsets.count, column >= 0 else { return nil }
        let separator = delimiter.asciiValue ?? UInt8(ascii: ",")
        let quote = UInt8(ascii: "\"")
        var i = rowOffsets[row]
        guard i <= utf8.count else { return nil }
        // Walk to the start of the field, then to its end.
        var field = 0
        var fieldStart = i
        var wasQuoted = false
        var quoted = false
        while i <= utf8.count {
            let atEnd = i == utf8.count
            let byte = atEnd ? 0 : utf8[i]
            if quoted {
                if byte == quote {
                    if i + 1 < utf8.count, utf8[i + 1] == quote { i += 2; continue }
                    quoted = false
                }
                i += 1
                continue
            }
            let endsRecord = atEnd || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r")
            if byte == separator || endsRecord {
                if field == column { return (fieldStart, i, wasQuoted, "") }
                if endsRecord {
                    // Short row: pad it out to the column.
                    return (i, i, false, String(repeating: String(delimiter), count: column - field))
                }
                field += 1
                fieldStart = i + 1
                wasQuoted = false
                i += 1
                continue
            }
            if byte == quote, i == fieldStart {
                quoted = true
                wasQuoted = true
            }
            i += 1
        }
        return nil
    }

    private func splice(_ utf8: [UInt8], _ from: Int, _ to: Int, _ replacement: String) -> String {
        String(decoding: utf8[..<from] + Array(replacement.utf8) + utf8[to...], as: UTF8.self)
    }

    /// A value as a field: quoted when it holds the delimiter, a quote or a
    /// line break (or `force`), quotes doubled.
    static func encode(_ value: String, delimiter: Character, force: Bool) -> String {
        let needsQuotes = force || value.contains(delimiter) || value.contains("\"") || value.contains("\n") || value.contains("\r")
        return needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
    }

    /// Rows serialized back with `delimiter`, quoting what needs it (for
    /// copying a selection).
    public static func serialize(_ rows: [[String]], delimiter: Character) -> String {
        rows.map { row in
            row.map { encode($0, delimiter: delimiter, force: false) }.joined(separator: String(delimiter))
        }.joined(separator: "\n")
    }
}
