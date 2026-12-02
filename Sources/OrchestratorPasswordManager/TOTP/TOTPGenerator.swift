import CryptoKit
import Foundation

/// RFC 6238 TOTP (Time-based One-Time Password) generator
public struct TOTPGenerator {
    /// Generate a TOTP code for the given secret
    /// - Parameters:
    ///   - secret: Base32-encoded secret key
    ///   - time: The time to use for code generation (defaults to now)
    ///   - period: Time step in seconds (usually 30)
    ///   - digits: Number of digits in the code (usually 6)
    /// - Returns: The TOTP code as a string, zero-padded to the specified digits
    public static func generate(
        secret: String,
        time: Date = Date(),
        period: Int = 30,
        digits: Int = 6
    ) -> String? {
        guard let secretData = base32Decode(secret) else {
            return nil
        }

        // Calculate the time counter (number of time steps since Unix epoch)
        let counter = UInt64(time.timeIntervalSince1970) / UInt64(period)

        // Convert counter to big-endian byte array
        var counterBigEndian = counter.bigEndian
        let counterData = withUnsafeBytes(of: &counterBigEndian) { Data($0) }

        // Compute HMAC-SHA1
        let key = SymmetricKey(data: secretData)
        let hmac = HMAC<Insecure.SHA1>.authenticationCode(for: counterData, using: key)
        let hmacBytes = [UInt8](Data(hmac))

        // Dynamic truncation (RFC 4226)
        let offset = Int(hmacBytes[hmacBytes.count - 1] & 0x0f)
        let truncatedHash = (UInt32(hmacBytes[offset]) & 0x7f) << 24
            | (UInt32(hmacBytes[offset + 1]) & 0xff) << 16
            | (UInt32(hmacBytes[offset + 2]) & 0xff) << 8
            | (UInt32(hmacBytes[offset + 3]) & 0xff)

        // Generate the OTP value
        let otp = truncatedHash % UInt32(pow(10.0, Double(digits)))

        // Zero-pad to the specified number of digits
        return String(format: "%0\(digits)d", otp)
    }

    /// Calculate seconds remaining until the next code
    /// - Parameter period: Time step in seconds
    /// - Returns: Seconds until the code changes
    public static func secondsRemaining(period: Int = 30) -> Int {
        let now = Date().timeIntervalSince1970
        let elapsed = Int(now) % period
        return period - elapsed
    }

    /// Calculate the progress percentage through the current period
    /// - Parameter period: Time step in seconds
    /// - Returns: Progress from 0.0 to 1.0
    public static func progress(period: Int = 30) -> Double {
        let now = Date().timeIntervalSince1970
        let elapsed = now.truncatingRemainder(dividingBy: Double(period))
        return elapsed / Double(period)
    }

    // MARK: - Base32 Decoding

    /// Decode a Base32-encoded string to Data
    /// Handles both uppercase and lowercase, and ignores spaces/hyphens
    private static func base32Decode(_ input: String) -> Data? {
        let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
        let alphabetArray = Array(alphabet)

        // Normalize input: uppercase, remove spaces and hyphens
        let normalized = input
            .uppercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "=", with: "")  // Remove padding

        var bits = ""
        for char in normalized {
            guard let index = alphabetArray.firstIndex(of: char) else {
                return nil  // Invalid character
            }
            bits += String(index, radix: 2).leftPadded(to: 5, with: "0")
        }

        // Convert bits to bytes
        var bytes: [UInt8] = []
        var currentBits = ""

        for bit in bits {
            currentBits.append(bit)
            if currentBits.count == 8 {
                if let byte = UInt8(currentBits, radix: 2) {
                    bytes.append(byte)
                }
                currentBits = ""
            }
        }

        return Data(bytes)
    }
}

// MARK: - String Extension

private extension String {
    func leftPadded(to length: Int, with character: Character) -> String {
        if count >= length { return self }
        return String(repeating: character, count: length - count) + self
    }
}

// MARK: - TOTP URL Parsing

extension TOTPGenerator {
    /// Parse a TOTP URI (otpauth://totp/...) and extract parameters
    /// Format: otpauth://totp/LABEL?secret=SECRET&period=30&digits=6&issuer=ISSUER
    struct TOTPParams {
        let secret: String
        let issuer: String?
        let account: String?
        let period: Int
        let digits: Int
    }

    /// Parse a TOTP URI
    static func parseURI(_ uri: String) -> TOTPParams? {
        guard let url = URL(string: uri),
              url.scheme == "otpauth",
              url.host == "totp" else {
            return nil
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let queryItems = components.queryItems else {
            return nil
        }

        var secret: String?
        var issuer: String?
        var period = 30
        var digits = 6

        for item in queryItems {
            switch item.name.lowercased() {
            case "secret":
                secret = item.value
            case "issuer":
                issuer = item.value
            case "period":
                if let value = item.value, let intValue = Int(value) {
                    period = intValue
                }
            case "digits":
                if let value = item.value, let intValue = Int(value) {
                    digits = intValue
                }
            default:
                break
            }
        }

        guard let secretValue = secret else { return nil }

        // Extract account from path (after the label)
        let path = url.path.dropFirst()  // Remove leading /
        let account = path.isEmpty ? nil : String(path)

        return TOTPParams(
            secret: secretValue,
            issuer: issuer,
            account: account,
            period: period,
            digits: digits
        )
    }

    /// Generate a TOTP URI from parameters
    static func generateURI(
        secret: String,
        issuer: String?,
        account: String?,
        period: Int = 30,
        digits: Int = 6
    ) -> String {
        var components = URLComponents()
        components.scheme = "otpauth"
        components.host = "totp"

        // Build the path/label
        if let issuer = issuer, let account = account {
            components.path = "/\(issuer):\(account)"
        } else if let account = account {
            components.path = "/\(account)"
        } else {
            components.path = "/Unknown"
        }

        var queryItems = [URLQueryItem(name: "secret", value: secret)]

        if let issuer = issuer {
            queryItems.append(URLQueryItem(name: "issuer", value: issuer))
        }

        if period != 30 {
            queryItems.append(URLQueryItem(name: "period", value: String(period)))
        }

        if digits != 6 {
            queryItems.append(URLQueryItem(name: "digits", value: String(digits)))
        }

        components.queryItems = queryItems

        return components.string ?? ""
    }
}
