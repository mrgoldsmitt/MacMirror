import Foundation
import CryptoKit
import CommonCrypto

/// Reconstructed cryptographic engines from SMARTMirrorApp (`phoenix` / DisplayNote Montage):
/// 1. `Cipher::decryptWithKey` / `Cipher::encryptWithKey` (AES-256-CBC with SHA-256 key derived from `montagebox_key-nopass.pem`)
/// 2. `TEA::encrypt` / `TEA::decrypt` (32-round Tiny Encryption Algorithm, `delta = 0x9e3779b9`, key = `"Please enter here your installer code"`)
/// 3. `Cipher::hmacSha1WithKey` & `Cipher::sha512WithKey` for DisplayNote REST API & STUN/TURN credential signing.
public enum CryptoService {

    /// Default hardcoded TEA key extracted from `SMARTMirrorApp` (`refran2_` at `0x1013008b8`)
    public static let defaultTEAKey = "Please enter here your installer code"

    // MARK: - AES-256-CBC (`Cipher::decryptWithKey` / `Cipher::encryptWithKey`)

    /// Derives the 32-byte AES-256 key by computing `SHA256(pemBytes)` of `montagebox_key-nopass.pem`
    public static func deriveClientSettingsKey(pemString: String) -> Data {
        // Normalize CRLF -> LF as QSslKey::toPem() outputs LF line endings
        let normalized = pemString.replacingOccurrences(of: "\r\n", with: "\n")
        let data = Data(normalized.utf8)
        let digest = SHA256.hash(data: data)
        return Data(digest)
    }

    /// Decrypts `ClientSettings.dn` format: `<base64_iv> <base64_ciphertext>` using AES-256-CBC with PKCS#7 padding.
    public static func decryptClientSettings(payload: String, key: Data) throws -> String {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let ivData = Data(base64Encoded: parts[0]),
              let cipherData = Data(base64Encoded: parts[1]),
              ivData.count == kCCBlockSizeAES128,
              key.count == kCCKeySizeAES256 else {
            throw CryptoError.invalidFormat
        }

        let decryptedData = try aes256CBC(operation: CCOperation(kCCDecrypt), data: cipherData, key: key, iv: ivData)
        guard let xml = String(data: decryptedData, encoding: .utf8) else {
            throw CryptoError.utf8DecodingFailed
        }
        return xml
    }

    /// Encrypts plaintext XML back into `ClientSettings.dn` format (`<base64_iv> <base64_ciphertext>`).
    public static func encryptClientSettings(plaintext: String, key: Data, iv: Data? = nil) throws -> String {
        guard key.count == kCCKeySizeAES256 else {
            throw CryptoError.invalidKeyLength
        }
        let ivData: Data
        if let providedIV = iv, providedIV.count == kCCBlockSizeAES128 {
            ivData = providedIV
        } else {
            var randomBytes = [UInt8](repeating: 0, count: kCCBlockSizeAES128)
            _ = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
            ivData = Data(randomBytes)
        }
        let plainData = Data(plaintext.utf8)
        let encryptedData = try aes256CBC(operation: CCOperation(kCCEncrypt), data: plainData, key: key, iv: ivData)
        return "\(ivData.base64EncodedString()) \(encryptedData.base64EncodedString())"
    }

    private static func aes256CBC(operation: CCOperation, data: Data, key: Data, iv: Data) throws -> Data {
        let outLength = data.count + kCCBlockSizeAES128
        var outBuffer = Data(count: outLength)
        var numBytesProcessed: size_t = 0

        let status = outBuffer.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { inBytes in
                iv.withUnsafeBytes { ivBytes in
                    key.withUnsafeBytes { keyBytes in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, kCCKeySizeAES256,
                            ivBytes.baseAddress,
                            inBytes.baseAddress, data.count,
                            outBytes.baseAddress, outLength,
                            &numBytesProcessed
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else {
            throw CryptoError.ccCryptFailed(status)
        }
        outBuffer.removeSubrange(numBytesProcessed..<outBuffer.count)
        return outBuffer
    }

    // MARK: - TEA (`TEA::encrypt` / `TEA::decrypt` at `0x100238740`)

    /// Converts a string into big-endian 32-bit words as reconstructed from `_convertStringToInt`:
    /// If `includeLengthPrefix` is true, word[0] = byteCount, followed by 4-byte chunks packed big-endian.
    public static func packTEAWords(_ input: String, includeLengthPrefix: Bool) -> [UInt32] {
        let bytes = Array(input.utf8)
        var words: [UInt32] = []
        if includeLengthPrefix {
            words.append(UInt32(bytes.count))
        }
        var index = 0
        while index < bytes.count {
            var word: UInt32 = 0
            for offset in 0..<4 {
                word <<= 8
                if index + offset < bytes.count {
                    word |= UInt32(bytes[index + offset])
                }
            }
            words.append(word)
            index += 4
        }
        if words.count % 2 != 0 {
            words.append(0)
        }
        return words
    }

    /// Reconstructed 32-round TEA encryption (`brew` at `0x100238dc0`, `delta = 0x9e3779b9`).
    /// Produces lowercase hex string matching `TEA::encrypt(std::string)`.
    public static func teaEncrypt(_ plaintext: String, keyString: String = defaultTEAKey) -> String {
        let keyWords = packTEAWords(keyString, includeLengthPrefix: false)
        guard keyWords.count >= 4 else { return "" }
        let k0 = keyWords[0], k1 = keyWords[1], k2 = keyWords[2], k3 = keyWords[3]

        var dataWords = packTEAWords(plaintext, includeLengthPrefix: true)
        let delta: UInt32 = 0x9e3779b9

        var i = 0
        while i + 1 < dataWords.count {
            var v0 = dataWords[i]
            var v1 = dataWords[i + 1]
            var sum: UInt32 = 0

            for _ in 0..<32 {
                sum = sum &+ delta
                let t0 = ((v1 << 4) &+ k0) ^ (v1 &+ sum) ^ ((v1 >> 5) &+ k1)
                v0 = v0 &+ t0
                let t1 = ((v0 << 4) &+ k2) ^ (v0 &+ sum) ^ ((v0 >> 5) &+ k3)
                v1 = v1 &+ t1
            }

            dataWords[i] = v0
            dataWords[i + 1] = v1
            i += 2
        }

        return dataWords.map { String(format: "%08x", $0) }.joined()
    }

    /// Reverses the 32-round TEA cipher (`unbrew` at `0x100239140`, `sum = 0xC6EF3720`).
    public static func teaDecrypt(_ hexCiphertext: String, keyString: String = defaultTEAKey) -> String? {
        let keyWords = packTEAWords(keyString, includeLengthPrefix: false)
        guard keyWords.count >= 4 else { return nil }
        let k0 = keyWords[0], k1 = keyWords[1], k2 = keyWords[2], k3 = keyWords[3]

        let cleanHex = hexCiphertext.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanHex.count % 16 == 0, !cleanHex.isEmpty else { return nil }

        var dataWords: [UInt32] = []
        var idx = cleanHex.startIndex
        while idx < cleanHex.endIndex {
            let nextIdx = cleanHex.index(idx, offsetBy: 8)
            guard let word = UInt32(cleanHex[idx..<nextIdx], radix: 16) else { return nil }
            dataWords.append(word)
            idx = nextIdx
        }

        let delta: UInt32 = 0x9e3779b9
        var i = 0
        while i + 1 < dataWords.count {
            var v0 = dataWords[i]
            var v1 = dataWords[i + 1]
            var sum: UInt32 = 0xC6EF3720 // delta * 32

            for _ in 0..<32 {
                let t1 = ((v0 << 4) &+ k2) ^ (v0 &+ sum) ^ ((v0 >> 5) &+ k3)
                v1 = v1 &- t1
                let t0 = ((v1 << 4) &+ k0) ^ (v1 &+ sum) ^ ((v1 >> 5) &+ k1)
                v0 = v0 &- t0
                sum = sum &- delta
            }

            dataWords[i] = v0
            dataWords[i + 1] = v1
            i += 2
        }

        guard let byteLength = dataWords.first.map({ Int($0) }),
              byteLength >= 0,
              byteLength <= (dataWords.count - 1) * 4 else {
            return nil
        }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(byteLength)
        for word in dataWords.dropFirst() {
            bytes.append(UInt8((word >> 24) & 0xFF))
            bytes.append(UInt8((word >> 16) & 0xFF))
            bytes.append(UInt8((word >> 8) & 0xFF))
            bytes.append(UInt8(word & 0xFF))
        }
        return String(bytes: bytes.prefix(byteLength), encoding: .utf8)
    }

    // MARK: - HMAC Signatures (`Cipher::hmacSha1WithKey` & `Cipher::sha512WithKey`)

    /// Generates Base64-encoded HMAC-SHA1 signature for `StunTurnManager` and `discovery::Service`
    public static func hmacSHA1Base64(message: String, key: String) -> String {
        let symmetricKey = SymmetricKey(data: Data(key.utf8))
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(message.utf8), using: symmetricKey)
        return Data(mac).base64EncodedString()
    }

    /// Generates hex-encoded HMAC-SHA512 signature for DisplayNote REST API requests
    public static func hmacSHA512Hex(message: String, key: String) -> String {
        let symmetricKey = SymmetricKey(data: Data(key.utf8))
        let mac = HMAC<SHA512>.authenticationCode(for: Data(message.utf8), using: symmetricKey)
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }

    public enum CryptoError: Error, LocalizedError {
        case invalidFormat
        case invalidKeyLength
        case ccCryptFailed(CCCryptorStatus)
        case utf8DecodingFailed

        public var errorDescription: String? {
            switch self {
            case .invalidFormat:
                return "Ungültiges ClientSettings.dn-Format (erwartet: <base64_iv> <base64_ciphertext>)."
            case .invalidKeyLength:
                return "Ungültige AES-256-Schlüssellänge."
            case .ccCryptFailed(let status):
                return "AES-256-CBC-Kryptofehler (Status \(status))."
            case .utf8DecodingFailed:
                return "Entschlüsselte Daten konnten nicht als UTF-8 gelesen werden."
            }
        }
    }
}
