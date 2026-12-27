import Foundation

/// Persisted PBKDF2 PIN verifier record stored in Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
public struct VaultPINRecord: Codable, Sendable, Equatable {
    public let salt: Data
    public let iterations: Int
    public let realPINHash: Data
    public let decoyPINHash: Data?

    public init(salt: Data, iterations: Int, realPINHash: Data, decoyPINHash: Data? = nil) {
        self.salt = salt
        self.iterations = iterations
        self.realPINHash = realPINHash
        self.decoyPINHash = decoyPINHash
    }
}

/// Coordinates Vault unlock/lock lifecycle, salted PBKDF2 PIN auth, Duress/Decoy PIN routing,
/// exponential failed-PIN backoff, and configurable auto-lock timeout.
public actor VaultSessionManager {
    public static let defaultMaxFreeAttempts: Int = 3
    public static let defaultPINAccount: String = "vault-pin-record-v1"
    private static let backoffSchedule: [TimeInterval] = [5, 15, 30, 60, 300]

    private let biometrics: any BiometricAuthenticating
    private let now: @Sendable () -> Date
    private let crypto: any VaultCryptoProviding
    private let keychain: (any KeychainStoring)?
    private let pinAccount: String
    private var pinSalt: Data?
    private var pinIterations: Int
    private var realPINHash: Data?
    private var decoyPINHash: Data?
    private var activeGrant: VaultAccessGrant?
    private var lastActivityAt: Date?
    private var autoLockInterval: VaultAutoLockInterval = .oneMinute
    private var failedAttempts: Int = 0
    private var lockoutUntil: Date?

    public init(
        biometrics: any BiometricAuthenticating,
        crypto: any VaultCryptoProviding = PlatformVaultCrypto(),
        keychain: (any KeychainStoring)? = nil,
        pinAccount: String = VaultSessionManager.defaultPINAccount,
        pinSalt: Data? = nil,
        pinIterations: Int = PlatformVaultCrypto.defaultPBKDF2Iterations,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.biometrics = biometrics
        self.crypto = crypto
        self.keychain = keychain
        self.pinAccount = pinAccount
        self.now = now

        if let keychain,
           let raw = try? keychain.loadRootKey(account: pinAccount),
           let record = try? JSONDecoder().decode(VaultPINRecord.self, from: raw),
           record.salt.count >= PlatformVaultCrypto.minimumSaltBytes {
            self.pinSalt = record.salt
            self.pinIterations = max(record.iterations, 10_000)
            self.realPINHash = record.realPINHash
            self.decoyPINHash = record.decoyPINHash
        } else {
            if let pinSalt, pinSalt.count >= PlatformVaultCrypto.minimumSaltBytes {
                self.pinSalt = pinSalt
            } else {
                self.pinSalt = try? crypto.randomBytes(count: 32)
            }
            self.pinIterations = max(pinIterations, 10_000)
        }
    }

    public var currentSalt: Data {
        pinSalt ?? Data()
    }

    public var currentGrant: VaultAccessGrant? {
        activeGrant
    }

    public var isUnlocked: Bool {
        activeGrant != nil
    }

    public var hasConfiguredPINs: Bool {
        realPINHash != nil
    }

    public var canUseBiometrics: Bool {
        biometrics.canEvaluateBiometrics()
    }

    public var currentFailedAttempts: Int {
        failedAttempts
    }

    public func configurePINs(realPIN: String, decoyPIN: String? = nil) throws {
        let salt: Data
        if let existingSalt = pinSalt, existingSalt.count >= PlatformVaultCrypto.minimumSaltBytes {
            salt = existingSalt
        } else {
            let generated = try crypto.randomBytes(count: 32)
            pinSalt = generated
            salt = generated
        }
        let realHash = try crypto.derivePasswordKey(
            password: "real|\(realPIN)",
            salt: salt,
            iterations: pinIterations
        )
        let decoyHash: Data?
        if let decoyPIN, !decoyPIN.isEmpty, decoyPIN != realPIN {
            decoyHash = try crypto.derivePasswordKey(
                password: "decoy|\(decoyPIN)",
                salt: salt,
                iterations: pinIterations
            )
        } else {
            decoyHash = nil
        }
        if let keychain {
            let record = VaultPINRecord(
                salt: salt,
                iterations: pinIterations,
                realPINHash: realHash,
                decoyPINHash: decoyHash
            )
            let encoded = try JSONEncoder().encode(record)
            try keychain.saveRootKey(encoded, account: pinAccount, requireBiometry: false)
        }
        self.realPINHash = realHash
        self.decoyPINHash = decoyHash
        failedAttempts = 0
        lockoutUntil = nil
    }

    public func setAutoLockInterval(_ interval: VaultAutoLockInterval) {
        self.autoLockInterval = interval
    }

    public func recordActivity() {
        if activeGrant != nil {
            lastActivityAt = now()
        }
    }

    @discardableResult
    public func checkAutoLockIfNeeded() -> Bool {
        guard activeGrant != nil, let lastActivityAt else { return false }
        let elapsed = now().timeIntervalSince(lastActivityAt)
        if autoLockInterval == .immediate || elapsed >= autoLockInterval.rawValue {
            lock()
            return true
        }
        return false
    }

    public func unlockWithBiometrics(reason: String = "Unlock AuPiDoX Secret Vault") async throws -> VaultAccessGrant {
        guard biometrics.canEvaluateBiometrics() else {
            throw CoreSecurityError.biometricsUnavailable
        }
        let authenticated = try await biometrics.evaluate(reason: reason)
        guard authenticated else {
            throw CoreSecurityError.authenticationFailed
        }
        resetBackoff()
        let grant = VaultAccessGrant(isDecoy: false, issuedAt: now())
        activeGrant = grant
        lastActivityAt = grant.issuedAt
        return grant
    }

    public func unlockWithPIN(_ pin: String) throws -> VaultAuthOutcome {
        guard let salt = pinSalt, realPINHash != nil else {
            return .denied
        }
        let currentTime = now()
        if let lockoutUntil, currentTime < lockoutUntil {
            let remaining = lockoutUntil.timeIntervalSince(currentTime)
            return .rateLimited(retryAfter: max(remaining, 0))
        }

        let realCandidate = try crypto.derivePasswordKey(
            password: "real|\(pin)",
            salt: salt,
            iterations: pinIterations
        )
        if let realPINHash, constantTimeEquals(realCandidate, realPINHash) {
            resetBackoff()
            let grant = VaultAccessGrant(isDecoy: false, issuedAt: currentTime)
            activeGrant = grant
            lastActivityAt = grant.issuedAt
            return .realVault(grant)
        }

        let decoyCandidate = try crypto.derivePasswordKey(
            password: "decoy|\(pin)",
            salt: salt,
            iterations: pinIterations
        )
        if let decoyPINHash, constantTimeEquals(decoyCandidate, decoyPINHash) {
            resetBackoff()
            let grant = VaultAccessGrant(isDecoy: true, issuedAt: currentTime)
            activeGrant = grant
            lastActivityAt = grant.issuedAt
            return .decoyVault(grant)
        }

        return recordFailedPINAttempt(at: currentTime)
    }

    public func validate(_ grant: VaultAccessGrant?) -> Bool {
        guard let grant, let activeGrant else { return false }
        return grant == activeGrant
    }

    public func lock() {
        activeGrant = nil
        lastActivityAt = nil
    }

    private func recordFailedPINAttempt(at currentTime: Date) -> VaultAuthOutcome {
        failedAttempts += 1
        if failedAttempts >= Self.defaultMaxFreeAttempts {
            let scheduleIndex = min(
                failedAttempts - Self.defaultMaxFreeAttempts,
                Self.backoffSchedule.count - 1
            )
            let delay = Self.backoffSchedule[scheduleIndex]
            lockoutUntil = currentTime.addingTimeInterval(delay)
            return .rateLimited(retryAfter: delay)
        }
        return .denied
    }

    private func resetBackoff() {
        failedAttempts = 0
        lockoutUntil = nil
    }

    private func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (lhsByte, rhsByte) in zip(lhs, rhs) {
            diff |= (lhsByte ^ rhsByte)
        }
        return diff == 0
    }
}

/// Copies sensitive Vault text with an automatic 30-second clipboard wipe guard.
public actor ClipboardGuard {
    private let pasteboard: any PasteboardWriting
    private var scheduledToken: UUID?
    private var capturedChangeCount: Int = 0

    public init(pasteboard: any PasteboardWriting) {
        self.pasteboard = pasteboard
    }

    public func copySensitive(_ text: String, expiresAfter: TimeInterval = 30) {
        pasteboard.setString(text)
        capturedChangeCount = pasteboard.changeCount
        let token = UUID()
        scheduledToken = token
        let delayNanos = UInt64(max(expiresAfter, 0) * 1_000_000_000)
        Task { [weak self] in
            if delayNanos > 0 {
                try? await Task.sleep(nanoseconds: delayNanos)
            }
            await self?.wipeIfUnchanged(token: token)
        }
    }

    public func wipeIfUnchanged(token: UUID? = nil) {
        if let token, token != scheduledToken {
            return
        }
        if pasteboard.changeCount == capturedChangeCount {
            pasteboard.clear()
        }
        scheduledToken = nil
    }
}
