import Foundation

/// BIP-173 bech32 (checksum constant 1, not bech32m), as age uses it for
/// `age1…` / `age1pq1…` recipients and `AGE-SECRET-KEY-1…` /
/// `AGE-SECRET-KEY-PQ-1…` identities. Unlike BIP-173,
/// age puts no 90-character cap on the string. Decoding accepts all
/// lowercase or all uppercase (never mixed).
enum Bech32 {
    private static let charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
    private static let generator: [UInt32] = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]

    private static func polymod(_ values: [UInt8]) -> UInt32 {
        var chk: UInt32 = 1
        for v in values {
            let top = chk >> 25
            chk = (chk & 0x1ffffff) << 5 ^ UInt32(v)
            for i in 0..<5 where (top >> UInt32(i)) & 1 == 1 {
                chk ^= generator[i]
            }
        }
        return chk
    }

    private static func expand(_ hrp: [UInt8]) -> [UInt8] {
        hrp.map { $0 >> 5 } + [0] + hrp.map { $0 & 31 }
    }

    /// Regroup bits (8 → 5 to encode, 5 → 8 to decode).
    static func convertBits(_ data: [UInt8], from: Int, to: Int, pad: Bool) -> [UInt8]? {
        var acc = 0, bits = 0
        var out: [UInt8] = []
        let maxv = (1 << to) - 1
        for value in data {
            guard Int(value) >> from == 0 else { return nil }
            acc = (acc << from) | Int(value)
            bits += from
            while bits >= to {
                bits -= to
                out.append(UInt8((acc >> bits) & maxv))
            }
        }
        if pad {
            if bits > 0 { out.append(UInt8((acc << (to - bits)) & maxv)) }
        } else if bits >= from || ((acc << (to - bits)) & maxv) != 0 {
            return nil
        }
        return out
    }

    /// Encode `data` under `hrp` (lowercase), e.g. ("age", 32 bytes).
    static func encode(hrp: String, data: Data) -> String {
        let h = Array(hrp.lowercased().utf8)
        let values = convertBits(Array(data), from: 8, to: 5, pad: true) ?? []
        let mod = polymod(expand(h) + values + [0, 0, 0, 0, 0, 0]) ^ 1
        let checksum = (0..<6).map { UInt8((mod >> UInt32(5 * (5 - $0))) & 31) }
        let chars = (values + checksum).map { charset[Int($0)] }
        return String(decoding: h + [UInt8(ascii: "1")] + chars, as: UTF8.self)
    }

    /// Decode a bech32 string into its (lowercased) hrp and data bytes.
    static func decode(_ string: String) -> (hrp: String, data: Data)? {
        let lower = string.lowercased(), upper = string.uppercased()
        guard string == lower || string == upper else { return nil }
        let bytes = Array(lower.utf8)
        guard bytes.allSatisfy({ $0 >= 33 && $0 <= 126 }),
              let sep = bytes.lastIndex(of: UInt8(ascii: "1")), sep >= 1, bytes.count - sep - 1 >= 6 else { return nil }
        let hrp = Array(bytes[..<sep])
        var values: [UInt8] = []
        for c in bytes[(sep + 1)...] {
            guard let i = charset.firstIndex(of: c) else { return nil }
            values.append(UInt8(i))
        }
        guard polymod(expand(hrp) + values) == 1,
              let data = convertBits(Array(values.dropLast(6)), from: 5, to: 8, pad: false) else { return nil }
        return (String(decoding: hrp, as: UTF8.self), Data(data))
    }
}
