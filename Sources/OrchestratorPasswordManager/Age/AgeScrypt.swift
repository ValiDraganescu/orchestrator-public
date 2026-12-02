import CryptoSwift
import Foundation

/// scrypt for age's passphrase recipients (r = 8, p = 1, 32 bytes). In its
/// own file: CryptoSwift's HMAC / HKDF names clash with CryptoKit's.
enum AgeScrypt {
    static func derive(passphrase: String, salt: Data, logN: Int) throws -> Data {
        Data(try Scrypt(password: Array(passphrase.utf8), salt: Array(salt), dkLen: 32, N: 1 << logN, r: 8, p: 1).calculate())
    }
}
