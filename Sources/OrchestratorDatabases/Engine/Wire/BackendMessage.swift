import Foundation
import NIOCore

/// One column of a RowDescription.
struct FieldDescription: Equatable {
    var name: String
    var typeOID: UInt32
}

/// The messages the server sends that the simple query protocol cares
/// about. Anything else decodes as `.other` and is ignored.
enum BackendMessage: Equatable {
    enum Authentication: Equatable {
        case ok
        case cleartextPassword
        case md5Password(salt: [UInt8])
        case sasl(mechanisms: [String])
        case saslContinue([UInt8])
        case saslFinal([UInt8])
        /// Kerberos, GSSAPI, SSPI: not supported.
        case unsupported(code: Int32)
    }

    case authentication(Authentication)
    case parameterStatus(name: String, value: String)
    case backendKeyData(processID: Int32, secretKey: Int32)
    /// `I` idle, `T` in a transaction, `E` in a failed transaction.
    case readyForQuery(UInt8)
    case rowDescription([FieldDescription])
    /// The raw row; `decodeDataRow` turns it into text values only when it
    /// is kept (rows past the limit are dropped undecoded).
    case dataRow(ByteBuffer)
    case commandComplete(String)
    case emptyQueryResponse
    /// Field code (`S`, `V`, `C`, `M`, `D`, `H`, `P`, …) → value.
    case error([UInt8: String])
    case notice([UInt8: String])
    case copyInResponse
    case copyOutResponse
    case copyBothResponse
    case copyData(ByteBuffer)
    case copyDone
    case other(UInt8)

    struct ProtocolError: Error, CustomStringConvertible {
        var description: String
    }

    /// The next whole message at `buffer`'s reader index, consuming it; nil
    /// when the buffer holds only part of one.
    static func parse(from buffer: inout ByteBuffer) throws -> BackendMessage? {
        guard let type: UInt8 = buffer.getInteger(at: buffer.readerIndex),
              let length: Int32 = buffer.getInteger(at: buffer.readerIndex + 1) else { return nil }
        guard length >= 4 else { throw ProtocolError(description: "message length \(length) for '\(Character(Unicode.Scalar(type)))'") }
        guard buffer.readableBytes >= 1 + Int(length) else { return nil }
        buffer.moveReaderIndex(forwardBy: 5)
        var payload = buffer.readSlice(length: Int(length) - 4)!
        return try decode(type: type, payload: &payload)
    }

    static func decode(type: UInt8, payload: inout ByteBuffer) throws -> BackendMessage {
        func bad(_ what: String) -> ProtocolError { ProtocolError(description: "malformed \(what)") }
        switch Character(Unicode.Scalar(type)) {
        case "R":
            guard let code: Int32 = payload.readInteger() else { throw bad("Authentication") }
            switch code {
            case 0: return .authentication(.ok)
            case 3: return .authentication(.cleartextPassword)
            case 5:
                guard let salt = payload.readBytes(length: 4) else { throw bad("AuthenticationMD5Password") }
                return .authentication(.md5Password(salt: salt))
            case 10:
                var mechanisms: [String] = []
                while let m = payload.readCString(), !m.isEmpty { mechanisms.append(m) }
                return .authentication(.sasl(mechanisms: mechanisms))
            case 11: return .authentication(.saslContinue(payload.readBytes(length: payload.readableBytes) ?? []))
            case 12: return .authentication(.saslFinal(payload.readBytes(length: payload.readableBytes) ?? []))
            default: return .authentication(.unsupported(code: code))
            }
        case "S":
            guard let name = payload.readCString(), let value = payload.readCString() else { throw bad("ParameterStatus") }
            return .parameterStatus(name: name, value: value)
        case "K":
            guard let pid: Int32 = payload.readInteger(), let key: Int32 = payload.readInteger() else { throw bad("BackendKeyData") }
            return .backendKeyData(processID: pid, secretKey: key)
        case "Z":
            guard let status: UInt8 = payload.readInteger() else { throw bad("ReadyForQuery") }
            return .readyForQuery(status)
        case "T":
            guard let count: Int16 = payload.readInteger() else { throw bad("RowDescription") }
            var fields: [FieldDescription] = []
            fields.reserveCapacity(Int(count))
            for _ in 0..<max(0, Int(count)) {
                // name, table OID, column number, type OID, type size, type modifier, format
                guard let name = payload.readCString(), let _: Int32 = payload.readInteger(), let _: Int16 = payload.readInteger(),
                      let oid: UInt32 = payload.readInteger(), let _: Int16 = payload.readInteger(),
                      let _: Int32 = payload.readInteger(), let _: Int16 = payload.readInteger() else { throw bad("RowDescription") }
                fields.append(FieldDescription(name: name, typeOID: oid))
            }
            return .rowDescription(fields)
        case "D": return .dataRow(payload)
        case "C":
            guard let tag = payload.readCString() else { throw bad("CommandComplete") }
            return .commandComplete(tag)
        case "I": return .emptyQueryResponse
        case "E": return .error(fields(&payload))
        case "N": return .notice(fields(&payload))
        case "G": return .copyInResponse
        case "H": return .copyOutResponse
        case "W": return .copyBothResponse
        case "d": return .copyData(payload)
        case "c": return .copyDone
        default: return .other(type)
        }
    }

    /// A DataRow's values as text; nil = SQL NULL.
    static func decodeDataRow(_ row: ByteBuffer) throws -> [String?] {
        var row = row
        guard let count: Int16 = row.readInteger() else { throw ProtocolError(description: "malformed DataRow") }
        var values: [String?] = []
        values.reserveCapacity(Int(count))
        for _ in 0..<max(0, Int(count)) {
            guard let length: Int32 = row.readInteger() else { throw ProtocolError(description: "malformed DataRow") }
            if length < 0 {
                values.append(nil)
            } else {
                guard let bytes = row.readSlice(length: Int(length)) else { throw ProtocolError(description: "malformed DataRow") }
                values.append(String(decoding: bytes.readableBytesView, as: UTF8.self))
            }
        }
        return values
    }

    private static func fields(_ payload: inout ByteBuffer) -> [UInt8: String] {
        var out: [UInt8: String] = [:]
        while let code: UInt8 = payload.readInteger(), code != 0 {
            out[code] = payload.readCString() ?? ""
        }
        return out
    }
}

extension DatabaseServerError {
    /// From an ErrorResponse's fields (`V` is the untranslated severity,
    /// `S` the localized one).
    init(fields: [UInt8: String]) {
        func f(_ c: Character) -> String? { fields[c.asciiValue!] }
        self.init(severity: f("V") ?? f("S") ?? "ERROR", sqlState: f("C") ?? "XX000", message: f("M") ?? "unknown error",
                  detail: f("D"), hint: f("H"), position: f("P").flatMap { Int($0) })
    }
}

extension ServerNotice {
    init(fields: [UInt8: String]) {
        func f(_ c: Character) -> String? { fields[c.asciiValue!] }
        self.init(severity: f("V") ?? f("S") ?? "NOTICE", message: f("M") ?? "", detail: f("D"), hint: f("H"))
    }
}
