#if canImport(CryptoKit)
import CryptoKit
import Foundation
import Security

internal enum AppleCryptoKitBackend {
    static func hkdfSHA256(
        ikm: Data,
        salt: Data,
        info: Data,
        outputByteCount: Int
    ) throws -> Data {
        let inputKey = SymmetricKey(data: ikm)
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: salt,
            info: info,
            outputByteCount: outputByteCount
        )
        return derived.withUnsafeBytes { Data($0) }
    }

    static func aesGCMEncrypt(
        plaintext: Data,
        key: Data,
        nonce: Data,
        associatedData: Data?
    ) throws -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let gcmNonce: AES.GCM.Nonce
        do {
            gcmNonce = try AES.GCM.Nonce(data: nonce)
        } catch {
            throw VaultCryptoError.invalidNonceLength(expected: 12, actual: nonce.count)
        }

        let sealedBox: AES.GCM.SealedBox
        do {
            if let aad = associatedData, !aad.isEmpty {
                sealedBox = try AES.GCM.seal(plaintext, using: symmetricKey, nonce: gcmNonce, authenticating: aad)
            } else {
                sealedBox = try AES.GCM.seal(plaintext, using: symmetricKey, nonce: gcmNonce)
            }
        } catch {
            throw VaultCryptoError.encryptionFailed
        }

        guard let combined = sealedBox.combined else {
            throw VaultCryptoError.encryptionFailed
        }
        return combined
    }

    static func aesGCMDecrypt(
        combined: Data,
        key: Data,
        associatedData: Data?
    ) throws -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(combined: combined)
        } catch {
            throw VaultCryptoError.authenticationFailed
        }

        do {
            if let aad = associatedData, !aad.isEmpty {
                return try AES.GCM.open(sealedBox, using: symmetricKey, authenticating: aad)
            } else {
                return try AES.GCM.open(sealedBox, using: symmetricKey)
            }
        } catch {
            throw VaultCryptoError.authenticationFailed
        }
    }

    static func pbkdf2SHA256(
        password: Data,
        salt: Data,
        iterations: Int,
        keyByteCount: Int
    ) throws -> Data {
        guard iterations > 0 else {
            throw VaultCryptoError.keyDerivationFailed
        }
        guard keyByteCount > 0 else {
            throw VaultCryptoError.invalidOutputByteCount(keyByteCount)
        }

        let hashLen = 32
        let blockCount = (keyByteCount + hashLen - 1) / hashLen
        let prfKey = SymmetricKey(data: password)
        var derived = Data()
        derived.reserveCapacity(blockCount * hashLen)

        for blockIndex in 1...blockCount {
            var blockInput = Data()
            blockInput.reserveCapacity(salt.count + 4)
            blockInput.append(salt)
            var bigEndianIndex = UInt32(blockIndex).bigEndian
            withUnsafeBytes(of: &bigEndianIndex) { blockInput.append(contentsOf: $0) }

            var uBlock = Data(HMAC<SHA256>.authenticationCode(for: blockInput, using: prfKey))
            var tAccum = uBlock

            if iterations > 1 {
                for _ in 2...iterations {
                    uBlock = Data(HMAC<SHA256>.authenticationCode(for: uBlock, using: prfKey))
                    for idx in 0..<hashLen {
                        tAccum[idx] ^= uBlock[idx]
                    }
                }
            }
            derived.append(tAccum)
        }

        return Data(derived.prefix(keyByteCount))
    }

    static func randomBytes(count: Int) throws -> Data {
        guard count > 0 else {
            return Data()
        }
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            MemoryZeroizer.zeroize(&bytes)
            throw VaultCryptoError.randomGenerationFailed
        }
        defer { MemoryZeroizer.zeroize(&bytes) }
        return Data(bytes)
    }
}
#endif
