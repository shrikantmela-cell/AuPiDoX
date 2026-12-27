import Foundation

public enum VaultCryptoError: Error, Sendable, Equatable {
    case invalidKeyLength(expected: Int, actual: Int)
    case invalidNonceLength(expected: Int, actual: Int)
    case invalidOutputByteCount(Int)
    case truncatedEnvelope(minimum: Int, actual: Int)
    case unsupportedVersion(UInt8)
    case authenticationFailed
    case keyDerivationFailed
    case randomGenerationFailed
    case encryptionFailed
}

public protocol VaultCryptoProviding: Sendable {
    func seal(_ plaintext: Data, key: Data, associatedData: Data?) throws -> Data
    func open(_ sealed: Data, key: Data, associatedData: Data?) throws -> Data
    func deriveKey(masterKey: Data, salt: Data, info: Data, outputByteCount: Int) throws -> Data
}

public extension VaultCryptoProviding {
    func deriveKey(masterKey: Data, salt: Data, info: Data) throws -> Data {
        try deriveKey(masterKey: masterKey, salt: salt, info: info, outputByteCount: 32)
    }

    func seal(_ plaintext: Data, key: Data) throws -> Data {
        try seal(plaintext, key: key, associatedData: nil)
    }

    func open(_ sealed: Data, key: Data) throws -> Data {
        try open(sealed, key: key, associatedData: nil)
    }
}
