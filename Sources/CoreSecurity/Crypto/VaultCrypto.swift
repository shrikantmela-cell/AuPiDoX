import Foundation

public struct VaultCrypto: VaultCryptoProviding, Sendable {
    public static let envelopeVersion: UInt8 = 0x01
    public static let keyByteCount: Int = 32
    public static let saltByteCount: Int = 32
    public static let nonceByteCount: Int = 12
    public static let tagByteCount: Int = 16
    public static let minimumEnvelopeByteCount: Int = 1 + saltByteCount + nonceByteCount + tagByteCount
    public static let envelopeInfo = Data("AuPiDoX.Envelope.v1".utf8)

    public init() {}

    public func seal(_ plaintext: Data, key: Data, associatedData: Data? = nil) throws -> Data {
        guard key.count == Self.keyByteCount else {
            throw VaultCryptoError.invalidKeyLength(expected: Self.keyByteCount, actual: key.count)
        }
        let salt = try randomBytes(count: Self.saltByteCount)
        let nonce = try randomBytes(count: Self.nonceByteCount)
        return try sealEnvelope(
            plaintext: plaintext,
            key: key,
            associatedData: associatedData,
            salt: salt,
            nonce: nonce
        )
    }

    public func open(_ sealed: Data, key: Data, associatedData: Data? = nil) throws -> Data {
        guard key.count == Self.keyByteCount else {
            throw VaultCryptoError.invalidKeyLength(expected: Self.keyByteCount, actual: key.count)
        }
        guard sealed.count >= Self.minimumEnvelopeByteCount else {
            throw VaultCryptoError.truncatedEnvelope(minimum: Self.minimumEnvelopeByteCount, actual: sealed.count)
        }

        let normalized = Data(sealed)
        let version = normalized[0]
        guard version == Self.envelopeVersion else {
            throw VaultCryptoError.unsupportedVersion(version)
        }

        let saltEnd = 1 + Self.saltByteCount
        let salt = Data(normalized[1..<saltEnd])
        let combinedGCM = Data(normalized[saltEnd..<normalized.count])

        var blobKey = try deriveKey(
            masterKey: key,
            salt: salt,
            info: Self.envelopeInfo,
            outputByteCount: Self.keyByteCount
        )
        defer { MemoryZeroizer.zeroize(&blobKey) }

        return try openGCMRaw(combined: combinedGCM, key: blobKey, associatedData: associatedData)
    }

    public func deriveKey(
        masterKey: Data,
        salt: Data,
        info: Data,
        outputByteCount: Int = 32
    ) throws -> Data {
        let maxHKDFOutput = 255 * 32
        guard outputByteCount > 0 && outputByteCount <= maxHKDFOutput else {
            throw VaultCryptoError.invalidOutputByteCount(outputByteCount)
        }
        #if canImport(CryptoKit)
        return try AppleCryptoKitBackend.hkdfSHA256(
            ikm: masterKey,
            salt: salt,
            info: info,
            outputByteCount: outputByteCount
        )
        #elseif os(Linux)
        return try LinuxOpenSSLBackend.hkdfSHA256(
            ikm: masterKey,
            salt: salt,
            info: info,
            outputByteCount: outputByteCount
        )
        #else
        throw VaultCryptoError.keyDerivationFailed
        #endif
    }

    public func sealGCMRaw(
        plaintext: Data,
        key: Data,
        nonce: Data,
        associatedData: Data? = nil
    ) throws -> Data {
        guard key.count == Self.keyByteCount else {
            throw VaultCryptoError.invalidKeyLength(expected: Self.keyByteCount, actual: key.count)
        }
        guard nonce.count == Self.nonceByteCount else {
            throw VaultCryptoError.invalidNonceLength(expected: Self.nonceByteCount, actual: nonce.count)
        }
        #if canImport(CryptoKit)
        return try AppleCryptoKitBackend.aesGCMEncrypt(
            plaintext: plaintext,
            key: key,
            nonce: nonce,
            associatedData: associatedData
        )
        #elseif os(Linux)
        return try LinuxOpenSSLBackend.aesGCMEncrypt(
            plaintext: plaintext,
            key: key,
            nonce: nonce,
            associatedData: associatedData
        )
        #else
        throw VaultCryptoError.encryptionFailed
        #endif
    }

    public func openGCMRaw(
        combined: Data,
        key: Data,
        associatedData: Data? = nil
    ) throws -> Data {
        guard key.count == Self.keyByteCount else {
            throw VaultCryptoError.invalidKeyLength(expected: Self.keyByteCount, actual: key.count)
        }
        let minRaw = Self.nonceByteCount + Self.tagByteCount
        guard combined.count >= minRaw else {
            throw VaultCryptoError.truncatedEnvelope(minimum: minRaw, actual: combined.count)
        }
        #if canImport(CryptoKit)
        return try AppleCryptoKitBackend.aesGCMDecrypt(
            combined: combined,
            key: key,
            associatedData: associatedData
        )
        #elseif os(Linux)
        return try LinuxOpenSSLBackend.aesGCMDecrypt(
            combined: combined,
            key: key,
            associatedData: associatedData
        )
        #else
        throw VaultCryptoError.authenticationFailed
        #endif
    }

    public func randomBytes(count: Int) throws -> Data {
        guard count >= 0 else {
            throw VaultCryptoError.invalidOutputByteCount(count)
        }
        if count == 0 {
            return Data()
        }
        #if canImport(CryptoKit)
        return try AppleCryptoKitBackend.randomBytes(count: count)
        #elseif os(Linux)
        return try LinuxOpenSSLBackend.randomBytes(count: count)
        #else
        throw VaultCryptoError.randomGenerationFailed
        #endif
    }

    public func pbkdf2SHA256(
        password: Data,
        salt: Data,
        iterations: Int,
        keyByteCount: Int = 32
    ) throws -> Data {
        guard iterations > 0 else {
            throw VaultCryptoError.keyDerivationFailed
        }
        guard keyByteCount > 0 else {
            throw VaultCryptoError.invalidOutputByteCount(keyByteCount)
        }
        #if canImport(CryptoKit)
        return try AppleCryptoKitBackend.pbkdf2SHA256(
            password: password,
            salt: salt,
            iterations: iterations,
            keyByteCount: keyByteCount
        )
        #elseif os(Linux)
        return try LinuxOpenSSLBackend.pbkdf2SHA256(
            password: password,
            salt: salt,
            iterations: iterations,
            keyByteCount: keyByteCount
        )
        #else
        throw VaultCryptoError.keyDerivationFailed
        #endif
    }

    internal func sealEnvelope(
        plaintext: Data,
        key: Data,
        associatedData: Data?,
        salt: Data,
        nonce: Data
    ) throws -> Data {
        guard key.count == Self.keyByteCount else {
            throw VaultCryptoError.invalidKeyLength(expected: Self.keyByteCount, actual: key.count)
        }
        guard salt.count == Self.saltByteCount else {
            throw VaultCryptoError.keyDerivationFailed
        }
        guard nonce.count == Self.nonceByteCount else {
            throw VaultCryptoError.invalidNonceLength(expected: Self.nonceByteCount, actual: nonce.count)
        }

        var blobKey = try deriveKey(
            masterKey: key,
            salt: salt,
            info: Self.envelopeInfo,
            outputByteCount: Self.keyByteCount
        )
        defer { MemoryZeroizer.zeroize(&blobKey) }

        let combinedGCM = try sealGCMRaw(
            plaintext: plaintext,
            key: blobKey,
            nonce: nonce,
            associatedData: associatedData
        )

        var envelope = Data()
        envelope.reserveCapacity(1 + salt.count + combinedGCM.count)
        envelope.append(Self.envelopeVersion)
        envelope.append(salt)
        envelope.append(combinedGCM)
        return envelope
    }
}
