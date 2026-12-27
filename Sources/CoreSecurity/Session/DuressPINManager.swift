import Foundation

public enum PINVerificationResult: Sendable, Equatable {
    case real
    case decoy
    case invalid
}

public enum DuressPINError: Error, Sendable, Equatable {
    case emptyPIN
    case pinTooShort(minimum: Int)
    case duressMatchesRealPIN
    case realPINNotConfigured
}

public struct PINVerifierRecord: Codable, Sendable, Equatable {
    public let salt: Data
    public let iterations: Int
    public let digest: Data

    public init(salt: Data, iterations: Int, digest: Data) {
        self.salt = salt
        self.iterations = iterations
        self.digest = digest
    }
}

// swiftlint:disable:next no_unchecked_sendable_abuse
public final class DuressPINManager: @unchecked Sendable {
    public static let defaultIterations: Int = 100_000
    public static let minimumPINLength: Int = 4
    public static let realAccount = "mivault.pin.real.verifier"
    public static let decoyAccount = "mivault.pin.duress.verifier"

    private let lock = NSLock()
    private let crypto: VaultCrypto
    private let keychain: any KeychainStoring
    private let iterations: Int

    public init(
        crypto: any VaultCryptoProviding = VaultCrypto(),
        keychain: any KeychainStoring,
        iterations: Int = DuressPINManager.defaultIterations
    ) {
        self.crypto = (crypto as? VaultCrypto) ?? VaultCrypto()
        self.keychain = keychain
        self.iterations = max(1, iterations)
    }

    public var hasRealPIN: Bool {
        lock.withLock {
            (try? loadRecord(account: Self.realAccount)) != nil
        }
    }

    public var hasDuressPIN: Bool {
        lock.withLock {
            (try? loadRecord(account: Self.decoyAccount)) != nil
        }
    }

    public func setRealPIN(_ pin: String) throws {
        try validatePINFormat(pin)

        var pinData = Data(pin.utf8)
        defer { MemoryZeroizer.zeroize(&pinData) }

        try lock.withLock {
            if let decoyRecord = try loadRecord(account: Self.decoyAccount),
               try matchesRecord(pinData: pinData, record: decoyRecord) {
                throw DuressPINError.duressMatchesRealPIN
            }

            let salt = try crypto.randomBytes(count: VaultCrypto.saltByteCount)
            var digest = try crypto.pbkdf2SHA256(
                password: pinData,
                salt: salt,
                iterations: iterations,
                keyByteCount: VaultCrypto.keyByteCount
            )
            defer { MemoryZeroizer.zeroize(&digest) }

            let record = PINVerifierRecord(salt: salt, iterations: iterations, digest: digest)
            let encoded = try JSONEncoder().encode(record)
            try keychain.saveRootKey(encoded, account: Self.realAccount, requireBiometry: false)
        }
    }

    public func setDuressPIN(_ pin: String) throws {
        try validatePINFormat(pin)

        var pinData = Data(pin.utf8)
        defer { MemoryZeroizer.zeroize(&pinData) }

        try lock.withLock {
            guard let realRecord = try loadRecord(account: Self.realAccount) else {
                throw DuressPINError.realPINNotConfigured
            }

            if try matchesRecord(pinData: pinData, record: realRecord) {
                throw DuressPINError.duressMatchesRealPIN
            }

            let salt = try crypto.randomBytes(count: VaultCrypto.saltByteCount)
            var digest = try crypto.pbkdf2SHA256(
                password: pinData,
                salt: salt,
                iterations: iterations,
                keyByteCount: VaultCrypto.keyByteCount
            )
            defer { MemoryZeroizer.zeroize(&digest) }

            let record = PINVerifierRecord(salt: salt, iterations: iterations, digest: digest)
            let encoded = try JSONEncoder().encode(record)
            try keychain.saveRootKey(encoded, account: Self.decoyAccount, requireBiometry: false)
        }
    }

    public func clearDuressPIN() throws {
        try lock.withLock {
            try keychain.deleteRootKey(account: Self.decoyAccount)
        }
    }

    public func verify(pin: String) -> PINVerificationResult {
        let (realRecord, decoyRecord) = lock.withLock {
            (
                try? loadRecord(account: Self.realAccount),
                try? loadRecord(account: Self.decoyAccount)
            )
        }

        let dummyRecord = PINVerifierRecord(
            salt: Data(repeating: 0x5A, count: VaultCrypto.saltByteCount),
            iterations: iterations,
            digest: Data(repeating: 0xA5, count: VaultCrypto.keyByteCount)
        )

        let effectiveReal = realRecord ?? dummyRecord
        let effectiveDecoy = decoyRecord ?? dummyRecord

        var pinData = Data(pin.utf8)
        defer { MemoryZeroizer.zeroize(&pinData) }

        let realMatches = verifySlot(pinData: pinData, record: effectiveReal) && (realRecord != nil)
        let decoyMatches = verifySlot(pinData: pinData, record: effectiveDecoy) && (decoyRecord != nil)

        guard !pin.isEmpty else {
            return .invalid
        }
        if realMatches {
            return .real
        }
        if decoyMatches {
            return .decoy
        }
        return .invalid
    }

    private func verifySlot(pinData: Data, record: PINVerifierRecord) -> Bool {
        (try? matchesRecord(pinData: pinData, record: record)) ?? false
    }

    private func matchesRecord(pinData: Data, record: PINVerifierRecord) throws -> Bool {
        guard !record.digest.isEmpty, record.iterations > 0 else {
            return false
        }
        var candidate = try crypto.pbkdf2SHA256(
            password: pinData,
            salt: record.salt,
            iterations: record.iterations,
            keyByteCount: record.digest.count
        )
        defer { MemoryZeroizer.zeroize(&candidate) }
        return MemoryZeroizer.constantTimeEqual(candidate, record.digest)
    }

    private func validatePINFormat(_ pin: String) throws {
        if pin.isEmpty {
            throw DuressPINError.emptyPIN
        }
        if pin.count < Self.minimumPINLength {
            throw DuressPINError.pinTooShort(minimum: Self.minimumPINLength)
        }
    }

    private func loadRecord(account: String) throws -> PINVerifierRecord? {
        guard let data = try keychain.loadRootKey(account: account) else {
            return nil
        }
        do {
            let record = try JSONDecoder().decode(PINVerifierRecord.self, from: data)
            guard !record.digest.isEmpty, record.iterations > 0 else {
                return nil
            }
            return record
        } catch is DecodingError {
            return nil
        }
    }
}
