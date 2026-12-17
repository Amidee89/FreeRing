import Foundation
import CommonCrypto
import Security

public enum RingCryptoError: Error, LocalizedError {
    case invalidKeyLength(Int)
    case invalidNonceLength(Int)
    case invalidKeyFormat(String)
    case commonCryptoFailed(CCCryptorStatus)
    case randomGenerationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidKeyLength(let count):
            return "Auth key must be 16 bytes (got \(count))"
        case .invalidNonceLength(let count):
            return "Nonce must be 15 or 16 bytes (got \(count))"
        case .invalidKeyFormat(let raw):
            return "Could not parse 16-byte AES auth key from '\(raw)'"
        case .commonCryptoFailed(let status):
            return "AES-128-ECB encryption failed (CCStatus \(status))"
        case .randomGenerationFailed(let status):
            return "SecRandomCopyBytes failed (OSStatus \(status))"
        }
    }
}

/// AES-128-ECB authentication and auth-key utilities (`AES/ECB/PKCS5Padding` on 15-byte nonce).
public enum RingCrypto {
    /// Generates a cryptographically secure random 16-byte authentication key for claiming/onboarding a ring.
    public static func generateRandomAuthKey() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw RingCryptoError.randomGenerationFailed(status)
        }
        return Data(bytes)
    }

    /// Parses a 16-byte authentication key from 32-char hex (`001122...` / `00:11:...`) or Base64 (`22-24 chars`).
    public static func parseAuthKey(_ input: String) throws -> Data {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hexData = FramingHelpers.data(fromHexString: trimmed), hexData.count == 16 {
            return hexData
        }
        if let b64 = Data(base64Encoded: trimmed), b64.count == 16 {
            return b64
        }
        throw RingCryptoError.invalidKeyFormat(trimmed)
    }

    /// Encrypts the 15-byte challenge from `GetAuthNonce` (`0x2f 0x01 0x2b`) using AES-128-ECB
    /// with PKCS#5/PKCS#7 padding (`0x01` appended as byte 15), producing a 16-byte ciphertext for `Authenticate`.
    /// Also accepts a pre-padded 16-byte block and encrypts with ECB no-padding.
    public static func encryptAuthNonce(_ nonce: Data, key: Data) throws -> Data {
        guard key.count == 16 else {
            throw RingCryptoError.invalidKeyLength(key.count)
        }
        let block16: Data
        if nonce.count == 15 {
            var padded = Data(capacity: 16)
            padded.append(nonce)
            padded.append(0x01) // PKCS#5 / PKCS#7 padding byte for 15 -> 16 bytes
            block16 = padded
        } else if nonce.count == 16 {
            block16 = nonce
        } else {
            throw RingCryptoError.invalidNonceLength(nonce.count)
        }
        return try aes128ECBEncryptBlock(block16, key: key)
    }

    /// Encrypts a single 16-byte block with AES-128-ECB (no padding).
    public static func aes128ECBEncryptBlock(_ block16: Data, key: Data) throws -> Data {
        guard key.count == 16 else { throw RingCryptoError.invalidKeyLength(key.count) }
        guard block16.count == 16 else { throw RingCryptoError.invalidNonceLength(block16.count) }

        var outBuffer = [UInt8](repeating: 0, count: 16 + kCCBlockSizeAES128)
        var outLength: size_t = 0

        let status: CCCryptorStatus = key.withUnsafeBytes { keyPtr in
            block16.withUnsafeBytes { inPtr in
                CCCrypt(
                    CCOperation(kCCEncrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionECBMode),
                    keyPtr.baseAddress, kCCKeySizeAES128,
                    nil,
                    inPtr.baseAddress, 16,
                    &outBuffer, outBuffer.count,
                    &outLength
                )
            }
        }
        guard status == kCCSuccess else {
            throw RingCryptoError.commonCryptoFailed(status)
        }
        return Data(outBuffer.prefix(min(outLength, 16)))
    }

    /// Scans an Oura Realm database dump or binary export for candidate 16-byte auth keys near `"authKey"` UTF-8 markers.
    public static func extractCandidateAuthKeys(fromRealmData data: Data) -> [Data] {
        guard let marker = "authKey".data(using: .utf8) else { return [] }
        var candidates: [Data] = []
        var searchRange = data.startIndex..<data.endIndex

        while let found = data.range(of: marker, in: searchRange) {
            let scanEnd = min(data.endIndex, found.upperBound + 64)
            // Heuristic: scan offsets after the field name for 16-byte non-zero sequences
            var cursor = found.upperBound
            while cursor + 16 <= scanEnd {
                let slice = Data(data[cursor..<(cursor + 16)])
                let nonZeroCount = slice.filter { $0 != 0 }.count
                let asciiOnly = slice.allSatisfy { ($0 >= 0x20 && $0 <= 0x7E) || $0 == 0 }
                if nonZeroCount >= 10 && !asciiOnly && !candidates.contains(slice) {
                    candidates.append(slice)
                }
                cursor += 1
            }
            searchRange = found.upperBound..<data.endIndex
        }
        return candidates
    }
}
