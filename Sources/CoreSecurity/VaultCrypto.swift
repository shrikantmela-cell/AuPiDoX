import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(COpenSSLLinux)
import COpenSSLLinux
#endif

/// Errors emitted by `CoreSecurity` cryptographic and session components.
public enum CoreSecurityError: Error, Equatable, Sendable {
    case invalidKeyLength
    case invalidIterationCount
    case invalidSaltLength
    case encryptionFailed
    case decryptionFailed
    case invalidCiphertextFormat
    case vaultLocked
    case invalidGrant
    case keychainFailure(Int32)
    case biometricsUnavailable
    case authenticationFailed
}

/// Capability token proving the user has unlocked the Secret Vault (or Decoy Vault).
/// Its initializer is `internal` to `CoreSecurity` so external modules cannot forge it.
public struct VaultAccessGrant: Sendable, Equatable {
    public let sessionID: UUID
    public let isDecoy: Bool
    public let issuedAt: Date

    internal init(sessionID: UUID = UUID(), isDecoy: Bool = false, issuedAt: Date = Date()) {
        self.sessionID = sessionID
        self.isDecoy = isDecoy
        self.issuedAt = issuedAt
    }
}

/// Outcome returned when attempting to unlock the Secret Vault via PIN.
public enum VaultAuthOutcome: Sendable, Equatable {
    case realVault(VaultAccessGrant)
    case decoyVault(VaultAccessGrant)
    case rateLimited(retryAfter: TimeInterval)
    case denied
}

/// Configurable Vault auto-lock timeout options.
public enum VaultAutoLockInterval: TimeInterval, CaseIterable, Sendable, Codable {
    case immediate = 0
    case thirtySeconds = 30
    case oneMinute = 60
    case fiveMinutes = 300
}

/// Non-optimizable in-memory buffer zeroization helper (`memset_s` on Darwin, `OPENSSL_cleanse` on Linux).
public final class MemoryZeroizer: Sendable {
    public static func zeroize(_ bytes: inout [UInt8]) {
        let count = bytes.count
        if count > 0 {
            bytes.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                #if canImport(Darwin)
                _ = memset_s(base, count, 0, count)
                #elseif canImport(COpenSSLLinux)
                OPENSSL_cleanse(base, count)
                #else
                memset(base, 0, count)
                #endif
            }
        }
        bytes.removeAll(keepingCapacity: false)
    }

    public static func zeroize(_ data: inout Data) {
        let count = data.count
        if count > 0 {
            data.withUnsafeMutableBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                #if canImport(Darwin)
                _ = memset_s(base, count, 0, count)
                #elseif canImport(COpenSSLLinux)
                OPENSSL_cleanse(base, count)
                #else
                memset(base, 0, count)
                #endif
            }
        }
        data = Data()
    }
}

/// Cryptographic abstraction for AES-256-GCM, HKDF-SHA256, and PBKDF2-HMAC-SHA256.
public protocol VaultCryptoProviding: Sendable {
    func seal(_ plaintext: Data, key: Data, associatedData: Data) throws -> Data
    func open(_ ciphertext: Data, key: Data, associatedData: Data) throws -> Data
    func deriveKey(rootKey: Data, salt: Data, info: Data) throws -> Data
    func derivePasswordKey(password: String, salt: Data, iterations: Int) throws -> Data
    func randomBytes(count: Int) throws -> Data
}

/// Default `VaultCryptoProviding` using Apple `CryptoKit`/`CommonCrypto` on Darwin and OpenSSL on Linux.
public struct PlatformVaultCrypto: VaultCryptoProviding {
    public static let defaultPBKDF2Iterations: Int = 600_000
    public static let minimumSaltBytes: Int = 16

    public init() {}

    public func seal(_ plaintext: Data, key: Data, associatedData: Data) throws -> Data {
        guard key.count == 32 else { throw CoreSecurityError.invalidKeyLength }
        #if canImport(CryptoKit)
        let symKey = SymmetricKey(data: key)
        let nonce = AES.GCM.Nonce()
        let box = try AES.GCM.seal(plaintext, using: symKey, nonce: nonce, authenticating: associatedData)
        guard let combined = box.combined else { throw CoreSecurityError.encryptionFailed }
        return combined
        #elseif canImport(COpenSSLLinux)
        let nonce = try randomBytes(count: 12)
        guard let ctx = EVP_CIPHER_CTX_new() else { throw CoreSecurityError.encryptionFailed }
        defer { EVP_CIPHER_CTX_free(ctx) }
        var out = [UInt8](repeating: 0, count: plaintext.count + 16)
        var outLen: Int32 = 0
        var finalLen: Int32 = 0
        var tag = [UInt8](repeating: 0, count: 16)
        let keyBytes = Array(key)
        let nonceBytes = Array(nonce)
        let aadBytes = Array(associatedData)
        let ptBytes = Array(plaintext)
        guard EVP_EncryptInit_ex(ctx, EVP_aes_256_gcm(), nil, nil, nil) == 1,
              EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, nil) == 1,
              EVP_EncryptInit_ex(ctx, nil, nil, keyBytes, nonceBytes) == 1 else {
            throw CoreSecurityError.encryptionFailed
        }
        if !aadBytes.isEmpty {
            guard EVP_EncryptUpdate(ctx, nil, &outLen, aadBytes, Int32(aadBytes.count)) == 1 else {
                throw CoreSecurityError.encryptionFailed
            }
        }
        if !ptBytes.isEmpty {
            guard EVP_EncryptUpdate(ctx, &out, &outLen, ptBytes, Int32(ptBytes.count)) == 1 else {
                throw CoreSecurityError.encryptionFailed
            }
        }
        guard EVP_EncryptFinal_ex(ctx, &out[Int(outLen)], &finalLen) == 1,
              EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, &tag) == 1 else {
            throw CoreSecurityError.encryptionFailed
        }
        var combined = Data()
        combined.append(nonce)
        combined.append(contentsOf: out.prefix(Int(outLen + finalLen)))
        combined.append(contentsOf: tag)
        return combined
        #else
        throw CoreSecurityError.encryptionFailed
        #endif
    }

    public func open(_ ciphertext: Data, key: Data, associatedData: Data) throws -> Data {
        guard key.count == 32 else { throw CoreSecurityError.invalidKeyLength }
        guard ciphertext.count >= 28 else { throw CoreSecurityError.invalidCiphertextFormat }
        #if canImport(CryptoKit)
        let symKey = SymmetricKey(data: key)
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            return try AES.GCM.open(box, using: symKey, authenticating: associatedData)
        } catch {
            throw CoreSecurityError.decryptionFailed
        }
        #elseif canImport(COpenSSLLinux)
        let bytes = Array(ciphertext)
        let nonceBytes = Array(bytes.prefix(12))
        let tagBytes = Array(bytes.suffix(16))
        let bodyBytes = Array(bytes[12..<(bytes.count - 16)])
        guard let ctx = EVP_CIPHER_CTX_new() else { throw CoreSecurityError.decryptionFailed }
        defer { EVP_CIPHER_CTX_free(ctx) }
        var out = [UInt8](repeating: 0, count: max(bodyBytes.count, 1))
        var outLen: Int32 = 0
        var finalLen: Int32 = 0
        var tagMutable = tagBytes
        let keyBytes = Array(key)
        let aadBytes = Array(associatedData)
        guard EVP_DecryptInit_ex(ctx, EVP_aes_256_gcm(), nil, nil, nil) == 1,
              EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, nil) == 1,
              EVP_DecryptInit_ex(ctx, nil, nil, keyBytes, nonceBytes) == 1 else {
            throw CoreSecurityError.decryptionFailed
        }
        if !aadBytes.isEmpty {
            guard EVP_DecryptUpdate(ctx, nil, &outLen, aadBytes, Int32(aadBytes.count)) == 1 else {
                throw CoreSecurityError.decryptionFailed
            }
        }
        if !bodyBytes.isEmpty {
            guard EVP_DecryptUpdate(ctx, &out, &outLen, bodyBytes, Int32(bodyBytes.count)) == 1 else {
                throw CoreSecurityError.decryptionFailed
            }
        }
        guard EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, 16, &tagMutable) == 1,
              EVP_DecryptFinal_ex(ctx, &out[Int(outLen)], &finalLen) == 1 else {
            throw CoreSecurityError.decryptionFailed
        }
        return Data(out.prefix(Int(outLen + finalLen)))
        #else
        throw CoreSecurityError.decryptionFailed
        #endif
    }

    /// HKDF-SHA256 key expansion for high-entropy cryptographic root keys (NOT for passwords/PINs).
    public func deriveKey(rootKey: Data, salt: Data, info: Data) throws -> Data {
        #if canImport(CryptoKit)
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: rootKey),
            salt: salt,
            info: info,
            outputByteCount: 32
        )
        return derived.withUnsafeBytes { Data($0) }
        #elseif canImport(COpenSSLLinux)
        var out = [UInt8](repeating: 0, count: 32)
        guard let pctx = EVP_PKEY_CTX_new_id(EVP_PKEY_HKDF, nil) else {
            throw CoreSecurityError.encryptionFailed
        }
        defer { EVP_PKEY_CTX_free(pctx) }
        var outLen = out.count
        let saltBytes = Array(salt)
        let keyBytes = Array(rootKey)
        let infoBytes = Array(info)
        guard EVP_PKEY_derive_init(pctx) == 1,
              EVP_PKEY_CTX_set_hkdf_md(pctx, EVP_sha256()) == 1,
              EVP_PKEY_CTX_set1_hkdf_salt(pctx, saltBytes, Int32(saltBytes.count)) == 1,
              EVP_PKEY_CTX_set1_hkdf_key(pctx, keyBytes, Int32(keyBytes.count)) == 1,
              EVP_PKEY_CTX_add1_hkdf_info(pctx, infoBytes, Int32(infoBytes.count)) == 1,
              EVP_PKEY_derive(pctx, &out, &outLen) == 1 else {
            throw CoreSecurityError.encryptionFailed
        }
        return Data(out)
        #else
        throw CoreSecurityError.encryptionFailed
        #endif
    }

    /// Salted PBKDF2-HMAC-SHA256 password-stretching KDF for human-chosen PINs and backup passwords.
    public func derivePasswordKey(
        password: String,
        salt: Data,
        iterations: Int = PlatformVaultCrypto.defaultPBKDF2Iterations
    ) throws -> Data {
        guard salt.count >= Self.minimumSaltBytes else { throw CoreSecurityError.invalidSaltLength }
        guard iterations >= 10_000 else { throw CoreSecurityError.invalidIterationCount }

        var derivedBytes = [UInt8](repeating: 0, count: 32)
        var passwordBytes = Array(password.utf8)
        let saltBytes = Array(salt)
        defer { MemoryZeroizer.zeroize(&passwordBytes) }

        #if canImport(CommonCrypto)
        let status = passwordBytes.withUnsafeBytes { pwdPtr in
            saltBytes.withUnsafeBytes { saltPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwdPtr.baseAddress?.assumingMemoryBound(to: Int8.self),
                    passwordBytes.count,
                    saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    saltBytes.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    &derivedBytes,
                    derivedBytes.count
                )
            }
        }
        guard status == kCCSuccess else {
            MemoryZeroizer.zeroize(&derivedBytes)
            throw CoreSecurityError.encryptionFailed
        }
        return Data(derivedBytes)
        #elseif canImport(COpenSSLLinux)
        let result = passwordBytes.withUnsafeBytes { pwdPtr in
            saltBytes.withUnsafeBytes { saltPtr in
                PKCS5_PBKDF2_HMAC(
                    pwdPtr.baseAddress?.assumingMemoryBound(to: CChar.self),
                    Int32(passwordBytes.count),
                    saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    Int32(saltBytes.count),
                    Int32(iterations),
                    EVP_sha256(),
                    Int32(derivedBytes.count),
                    &derivedBytes
                )
            }
        }
        guard result == 1 else {
            MemoryZeroizer.zeroize(&derivedBytes)
            throw CoreSecurityError.encryptionFailed
        }
        return Data(derivedBytes)
        #else
        throw CoreSecurityError.encryptionFailed
        #endif
    }

    public func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: max(count, 0))
        #if canImport(CryptoKit)
        let key = SymmetricKey(size: .init(bitCount: max(count, 1) * 8))
        return key.withUnsafeBytes { Data($0.prefix(count)) }
        #elseif canImport(COpenSSLLinux)
        guard RAND_bytes(&bytes, Int32(bytes.count)) == 1 else {
            throw CoreSecurityError.encryptionFailed
        }
        return Data(bytes)
        #else
        throw CoreSecurityError.encryptionFailed
        #endif
    }
}
