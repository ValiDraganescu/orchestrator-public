import CryptoKit
import Foundation

/// age v1 (https://age-encryption.org/v1), written here on CryptoKit +
/// CryptoSwift's scrypt so files interoperate with `age` / `rage`:
/// X25519 recipients, age 1.3's post-quantum `mlkem768x25519` recipients
/// (`AgePostQuantum.swift`), passphrase (scrypt) recipients, the ASCII
/// armor, and the 64 KiB ChaCha20-Poly1305 STREAM payload. Encrypting and
/// decrypting stream from an `AgeInput` to an `AgeOutput`, so file size is
/// unbounded.
/// SSH recipients and plugins aren't supported; their stanzas are skipped
/// on decrypt like any unknown one.
public enum Age {
    public enum Recipient {
        case x25519(Curve25519.KeyAgreement.PublicKey)
        /// `age1pq1…`: ML-KEM-768 + X25519 (X-Wing). Can't be mixed with
        /// classic (X25519) recipients, as age refuses too.
        case mlkem768x25519(XWingMLKEM768X25519.PublicKey)
        /// A passphrase; must be the only recipient. `logN` is scrypt's
        /// work factor (age's default 18: about a second).
        case passphrase(String, logN: Int = 18)
    }

    public enum Identity {
        case x25519(Curve25519.KeyAgreement.PrivateKey)
        /// `AGE-SECRET-KEY-PQ-1…`
        case mlkem768x25519(XWingMLKEM768X25519.PrivateKey)
        /// Refuses files whose work factor is above `maxLogN` (age's cap).
        case passphrase(String, maxLogN: Int = 22)
    }

    public enum AgeError: LocalizedError, Equatable {
        case notAgeFile
        case malformedHeader(String)
        case noMatchingKey
        case wrongPassphrase
        case passphraseMustBeAlone
        case postQuantumMixedWithClassic
        case workFactorTooHigh(Int)
        case headerMACMismatch
        case payloadCorrupted
        case truncated
        case noRecipients

        public var errorDescription: String? {
            switch self {
            case .notAgeFile: return "This isn't an age-encrypted file."
            case .malformedHeader(let why): return "The age header is malformed (\(why))."
            case .noMatchingKey: return "None of the chosen keys can open this file."
            case .wrongPassphrase: return "Wrong passphrase."
            case .passphraseMustBeAlone: return "A passphrase can't be combined with other recipients."
            case .postQuantumMixedWithClassic:
                return "Post-quantum keys (age1pq1\u{2026}) can't be combined with classic keys (age1\u{2026}): the file would be open to quantum computers."
            case .workFactorTooHigh(let n): return "The file's passphrase work factor (2^\(n)) is too high."
            case .headerMACMismatch: return "The age header failed its integrity check."
            case .payloadCorrupted: return "The file's contents failed their integrity check (corrupted or tampered with)."
            case .truncated: return "The file is truncated."
            case .noRecipients: return "Pick at least one recipient."
            }
        }
    }

    /// What a file's header says about how it can be opened.
    public struct HeaderInfo: Equatable {
        /// The file was encrypted to a passphrase.
        public var isPassphrase: Bool
        /// Number of X25519 recipients.
        public var x25519Count: Int
        /// Number of post-quantum (`mlkem768x25519`) recipients.
        public var postQuantumCount: Int = 0
        public var isArmored: Bool
    }

    static let version = "age-encryption.org/v1"
    static let chunkSize = 64 * 1024
    static let armorBegin = "-----BEGIN AGE ENCRYPTED FILE-----"
    static let armorEnd = "-----END AGE ENCRYPTED FILE-----"

    // MARK: - Encrypt

    public static func encrypt<I: AgeInput, O: AgeOutput>(
        from input: I, to output: inout O, recipients: [Recipient], armor: Bool = false
    ) throws {
        guard !recipients.isEmpty else { throw AgeError.noRecipients }
        if recipients.count > 1, recipients.contains(where: { if case .passphrase = $0 { return true }; return false }) {
            throw AgeError.passphraseMustBeAlone
        }
        let postQuantum = recipients.filter { if case .mlkem768x25519 = $0 { return true }; return false }.count
        if postQuantum > 0, postQuantum < recipients.count { throw AgeError.postQuantumMixedWithClassic }
        if armor {
            var armored = try ArmorWriter(output: output)
            try encryptBinary(from: input, to: &armored, recipients: recipients)
            try armored.finish()
            output = armored.output
        } else {
            try encryptBinary(from: input, to: &output, recipients: recipients)
        }
    }

    /// Encrypt bytes in memory (tests, small payloads).
    public static func encrypt(_ data: Data, recipients: [Recipient], armor: Bool = false) throws -> Data {
        var out = AgeDataOutput()
        try encrypt(from: AgeDataInput(data), to: &out, recipients: recipients, armor: armor)
        return out.data
    }

    private static func encryptBinary<I: AgeInput, O: AgeOutput>(
        from input: I, to output: inout O, recipients: [Recipient]
    ) throws {
        let fileKey = randomBytes(16)
        var header = version + "\n"
        for recipient in recipients {
            header += try wrap(fileKey: fileKey, for: recipient).encoded()
        }
        header += "---"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(header.utf8), using: hkdf(fileKey, salt: Data(), info: "header"))
        header += " " + rawBase64(Data(mac)) + "\n"
        try output.write(Data(header.utf8))

        let nonce = randomBytes(16)
        try output.write(nonce)
        let key = hkdf(fileKey, salt: nonce, info: "payload")
        var reader = AgeReader(input)
        var counter: UInt64 = 0
        var chunk = try reader.read(chunkSize)
        while true {
            let next = try reader.read(chunkSize)
            let last = next.isEmpty
            let box = try ChaChaPoly.seal(chunk, using: key, nonce: streamNonce(counter, last: last))
            try output.write(box.ciphertext + box.tag)
            if last { break }
            chunk = next
            counter += 1
        }
    }

    private static func wrap(fileKey: Data, for recipient: Recipient) throws -> Stanza {
        switch recipient {
        case .x25519(let publicKey):
            let ephemeral = Curve25519.KeyAgreement.PrivateKey()
            let share = ephemeral.publicKey.rawRepresentation
            let shared = try ephemeral.sharedSecretFromKeyAgreement(with: publicKey).withUnsafeBytes { Data($0) }
            let wrapKey = hkdf(shared, salt: share + publicKey.rawRepresentation, info: "age-encryption.org/v1/X25519")
            let body = try sealZeroNonce(fileKey, key: wrapKey)
            return Stanza(type: "X25519", args: [rawBase64(share)], body: body)
        case .mlkem768x25519(let publicKey):
            return try wrapPostQuantum(fileKey: fileKey, for: publicKey)
        case .passphrase(let passphrase, let logN):
            let salt = randomBytes(16)
            let key = try scrypt(passphrase, salt: salt, logN: logN)
            return Stanza(type: "scrypt", args: [rawBase64(salt), String(logN)], body: try sealZeroNonce(fileKey, key: key))
        }
    }

    // MARK: - Decrypt

    /// Decrypt `input` (binary or armored) into `output` with the first
    /// identity that opens it.
    public static func decrypt<I: AgeInput, O: AgeOutput>(
        from input: I, to output: inout O, identities: [Identity]
    ) throws {
        var reader = AgeReader(input)
        if try isArmored(&reader) {
            reader = AgeReader(AgeDataInput(try dearmor(&reader)))
        }
        let parsed = try parseHeader(&reader)
        let fileKey = try unwrap(parsed.stanzas, identities: identities)
        let expected = HMAC<SHA256>.authenticationCode(for: parsed.macInput, using: hkdf(fileKey, salt: Data(), info: "header"))
        guard Data(expected) == parsed.mac else { throw AgeError.headerMACMismatch }

        let nonce = try reader.read(16)
        guard nonce.count == 16 else { throw AgeError.truncated }
        let key = hkdf(fileKey, salt: nonce, info: "payload")
        let sealedChunk = chunkSize + 16
        var counter: UInt64 = 0
        var chunk = try reader.read(sealedChunk)
        while true {
            let next = try reader.read(sealedChunk)
            let last = next.isEmpty
            guard chunk.count >= 16 else { throw AgeError.truncated }
            let box = try ChaChaPoly.SealedBox(
                nonce: streamNonce(counter, last: last),
                ciphertext: chunk.prefix(chunk.count - 16), tag: chunk.suffix(16))
            let plain: Data
            do { plain = try ChaChaPoly.open(box, using: key) } catch { throw AgeError.payloadCorrupted }
            // Only an empty file may end in an empty chunk.
            if last, plain.isEmpty, counter > 0 { throw AgeError.payloadCorrupted }
            try output.write(plain)
            if last { break }
            chunk = next
            counter += 1
        }
    }

    public static func decrypt(_ data: Data, identities: [Identity]) throws -> Data {
        var out = AgeDataOutput()
        try decrypt(from: AgeDataInput(data), to: &out, identities: identities)
        return out.data
    }

    /// Read just enough of a file to say how it opens.
    public static func inspect<I: AgeInput>(_ input: I) throws -> HeaderInfo {
        var reader = AgeReader(input)
        let armored = try isArmored(&reader)
        if armored {
            reader = AgeReader(AgeDataInput(try dearmor(&reader)))
        }
        let parsed = try parseHeader(&reader)
        return HeaderInfo(
            isPassphrase: parsed.stanzas.contains { $0.type == "scrypt" },
            x25519Count: parsed.stanzas.filter { $0.type == "X25519" }.count,
            postQuantumCount: parsed.stanzas.filter { $0.type == pqStanzaType }.count,
            isArmored: armored)
    }

    private static func unwrap(_ stanzas: [Stanza], identities: [Identity]) throws -> Data {
        let hasScrypt = stanzas.contains { $0.type == "scrypt" }
        if hasScrypt, stanzas.count != 1 { throw AgeError.malformedHeader("scrypt stanza isn't alone") }
        var sawPassphrase = false
        for identity in identities {
            for stanza in stanzas {
                switch (identity, stanza.type) {
                case (.x25519(let privateKey), "X25519"):
                    guard stanza.args.count == 1, let share = decodeRawBase64(stanza.args[0]), share.count == 32,
                          stanza.body.count == 32 else { throw AgeError.malformedHeader("bad X25519 stanza") }
                    guard let theirs = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: share),
                          let shared = try? privateKey.sharedSecretFromKeyAgreement(with: theirs).withUnsafeBytes({ Data($0) }),
                          shared != Data(count: 32) else { continue }
                    let wrapKey = hkdf(shared, salt: share + privateKey.publicKey.rawRepresentation,
                                       info: "age-encryption.org/v1/X25519")
                    if let fileKey = try? openZeroNonce(stanza.body, key: wrapKey), fileKey.count == 16 {
                        return fileKey
                    }
                case (.mlkem768x25519(let privateKey), pqStanzaType):
                    if let fileKey = try unwrapPostQuantum(stanza, with: privateKey) { return fileKey }
                case (.passphrase(let passphrase, let maxLogN), "scrypt"):
                    sawPassphrase = true
                    guard stanza.args.count == 2, let salt = decodeRawBase64(stanza.args[0]), salt.count == 16,
                          let logN = Int(stanza.args[1]), String(logN) == stanza.args[1], logN > 0,
                          stanza.body.count == 32 else { throw AgeError.malformedHeader("bad scrypt stanza") }
                    guard logN <= maxLogN else { throw AgeError.workFactorTooHigh(logN) }
                    let key = try scrypt(passphrase, salt: salt, logN: logN)
                    if let fileKey = try? openZeroNonce(stanza.body, key: key), fileKey.count == 16 {
                        return fileKey
                    }
                default:
                    continue
                }
            }
        }
        throw sawPassphrase ? AgeError.wrongPassphrase : AgeError.noMatchingKey
    }

    // MARK: - Header

    struct Stanza {
        var type: String
        var args: [String]
        var body: Data

        func encoded() -> String {
            var s = "-> " + ([type] + args).joined(separator: " ") + "\n"
            let b64 = rawBase64(body)
            var index = b64.startIndex
            // Body lines are 64 columns; the last is always shorter (so
            // empty when the body fills its lines exactly).
            while true {
                let end = b64.index(index, offsetBy: 64, limitedBy: b64.endIndex) ?? b64.endIndex
                let line = b64[index..<end]
                s += line + "\n"
                if line.count < 64 { break }
                index = end
            }
            return s
        }
    }

    struct ParsedHeader {
        var stanzas: [Stanza]
        /// The header bytes the MAC covers: through "---".
        var macInput: Data
        var mac: Data
    }

    static func parseHeader(_ reader: inout AgeReader) throws -> ParsedHeader {
        var raw = Data()
        func line() throws -> String {
            guard let bytes = try reader.readLine() else { throw AgeError.truncated }
            raw.append(bytes)
            guard let s = String(data: bytes.dropLast(), encoding: .utf8) else { throw AgeError.malformedHeader("not text") }
            return s
        }
        guard let first = try? line(), first == version else { throw AgeError.notAgeFile }
        var stanzas: [Stanza] = []
        while true {
            let l = try line()
            if l.hasPrefix("--- ") || l == "---" {
                let macText = String(l.dropFirst(4))
                guard let mac = decodeRawBase64(macText), mac.count == 32 else { throw AgeError.malformedHeader("bad MAC") }
                // The MAC covers the header through "---", not the space.
                let input = raw.prefix(raw.count - (l.utf8.count + 1) + 3)
                guard !stanzas.isEmpty else { throw AgeError.malformedHeader("no recipients") }
                return ParsedHeader(stanzas: stanzas, macInput: Data(input), mac: mac)
            }
            guard l.hasPrefix("-> ") else { throw AgeError.malformedHeader("unexpected line") }
            let parts = l.dropFirst(3).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard let type = parts.first, !type.isEmpty, parts.allSatisfy({ !$0.isEmpty }) else {
                throw AgeError.malformedHeader("bad stanza line")
            }
            var body = Data()
            while true {
                let b = try line()
                guard b.count <= 64, let chunk = decodeRawBase64(b) else { throw AgeError.malformedHeader("bad stanza body") }
                body.append(chunk)
                if b.count < 64 { break }
            }
            stanzas.append(Stanza(type: type, args: Array(parts.dropFirst()), body: body))
        }
    }

    // MARK: - Armor

    static func isArmored(_ reader: inout AgeReader) throws -> Bool {
        let head = try reader.peek(armorBegin.utf8.count + 64)
        let text = String(decoding: head, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix(armorBegin)
    }

    /// The binary inside an armored file (armored files are read whole).
    static func dearmor(_ reader: inout AgeReader) throws -> Data {
        var all = Data()
        while true {
            let more = try reader.read(1 << 20)
            if more.isEmpty { break }
            all.append(more)
        }
        let text = String(decoding: all, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
        guard lines.count >= 2, lines.first == armorBegin, lines.last == armorEnd else {
            throw AgeError.malformedHeader("bad armor")
        }
        let body = lines.dropFirst().dropLast()
        guard body.dropLast().allSatisfy({ $0.count == 64 }), (body.last?.count ?? 0) <= 64,
              let data = Data(base64Encoded: body.joined()) else {
            throw AgeError.malformedHeader("bad armor body")
        }
        return data
    }

    /// Armors a binary age stream as it's written: 48 bytes per 64-column line.
    struct ArmorWriter<O: AgeOutput>: AgeOutput {
        var output: O
        private var pending = Data()

        init(output: O) throws {
            self.output = output
            try self.output.write(Data((armorBegin + "\n").utf8))
        }

        mutating func write(_ data: Data) throws {
            pending.append(data)
            let whole = pending.count / 48 * 48
            guard whole > 0 else { return }
            var text = ""
            var offset = pending.startIndex
            while offset < pending.startIndex + whole {
                text += pending.subdata(in: offset..<offset + 48).base64EncodedString() + "\n"
                offset += 48
            }
            pending = Data(pending.suffix(from: offset))
            try output.write(Data(text.utf8))
        }

        mutating func finish() throws {
            var text = ""
            if !pending.isEmpty { text += pending.base64EncodedString() + "\n" }
            text += armorEnd + "\n"
            try output.write(Data(text.utf8))
        }
    }

    // MARK: - Primitives

    static func streamNonce(_ counter: UInt64, last: Bool) throws -> ChaChaPoly.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        var c = counter
        for i in stride(from: 10, through: 0, by: -1) {
            bytes[i] = UInt8(c & 0xff)
            c >>= 8
        }
        bytes[11] = last ? 1 : 0
        return try ChaChaPoly.Nonce(data: bytes)
    }

    static func hkdf(_ ikm: Data, salt: Data, info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt,
                               info: Data(info.utf8), outputByteCount: 32)
    }

    static func sealZeroNonce(_ plaintext: Data, key: SymmetricKey) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: ChaChaPoly.Nonce(data: Data(count: 12)))
        return box.ciphertext + box.tag
    }

    static func openZeroNonce(_ sealed: Data, key: SymmetricKey) throws -> Data {
        let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: Data(count: 12)),
                                           ciphertext: sealed.prefix(sealed.count - 16), tag: sealed.suffix(16))
        return try ChaChaPoly.open(box, using: key)
    }

    static func scrypt(_ passphrase: String, salt: Data, logN: Int) throws -> SymmetricKey {
        let fullSalt = Data("age-encryption.org/v1/scrypt".utf8) + salt
        return SymmetricKey(data: try AgeScrypt.derive(passphrase: passphrase, salt: fullSalt, logN: logN))
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    /// Base64 without padding (age's header encoding).
    static func rawBase64(_ data: Data) -> String {
        var s = data.base64EncodedString()
        while s.hasSuffix("=") { s.removeLast() }
        return s
    }

    /// Strict: no padding, no stray characters, canonical trailing bits.
    static func decodeRawBase64(_ s: String) -> Data? {
        guard !s.contains("="), s.count % 4 != 1 else { return nil }
        let padded = s + String(repeating: "=", count: (4 - s.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), rawBase64(data) == s else { return nil }
        return data
    }
}
