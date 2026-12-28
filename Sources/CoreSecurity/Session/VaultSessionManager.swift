import Foundation

public enum VaultAuthOutcome: Sendable {
    case realVault(VaultAccessGrant)
    case decoyVault(VaultAccessGrant)
    case denied
}

public enum VaultSessionError: Error, Sendable, Equatable {
    case invalidGrant
    case keyGenerationFailed
}

// swiftlint:disable:next no_unchecked_sendable_abuse
public final class VaultSessionManager: @unchecked Sendable {
    public static let rootKeyAccount = "mivault.vault.master.rootkey"
    public static let decoyKeyAccount = "mivault.decoy.master.rootkey"

    private let lockObject = NSLock()
    private let keyProvisionLock = NSLock()
    private let crypto: VaultCrypto
    private let keychain: any KeychainStoring
    private let biometrics: any BiometricAuthenticating
    private let duressPINManager: DuressPINManager
    private let autoLockTimer: AutoLockTimer
    private let now: @Sendable () -> Date

    private var _activeGrant: VaultAccessGrant?
    private var _cachedMasterKey: ZeroizableData?
    private var _onLockHandler: (@Sendable () -> Void)?
    private var _lockGeneration: UInt64 = 0
    private var _latestBiometricRequestID: UInt64 = 0
    private var _failedPINAttempts: Int = 0
    private var _lockoutUntil: Date?

    public init(
        crypto: any VaultCryptoProviding = VaultCrypto(),
        keychain: any KeychainStoring,
        biometrics: any BiometricAuthenticating,
        duressPINManager: DuressPINManager,
        autoLockTimer: AutoLockTimer = AutoLockTimer(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.crypto = (crypto as? VaultCrypto) ?? VaultCrypto()
        self.keychain = keychain
        self.biometrics = biometrics
        self.duressPINManager = duressPINManager
        self.autoLockTimer = autoLockTimer
        self.now = now
    }

    public var isUnlocked: Bool {
        lockObject.withLock {
            _activeGrant?.isValid ?? false
        }
    }

    public var activeGrant: VaultAccessGrant? {
        lockObject.withLock {
            guard let grant = _activeGrant, grant.isValid else {
                return nil
            }
            return grant
        }
    }

    public var hasConfiguredPIN: Bool {
        duressPINManager.hasRealPIN
    }

    public var hasDuressPIN: Bool {
        duressPINManager.hasDuressPIN
    }

    public var canUseBiometrics: Bool {
        biometrics.canEvaluateBiometrics()
    }

    public var currentAutoLockInterval: AutoLockInterval {
        autoLockTimer.interval
    }

    public func configurePINs(realPIN: String, decoyPIN: String? = nil) throws {
        try duressPINManager.setRealPIN(realPIN)
        if let decoyPIN, !decoyPIN.isEmpty {
            try duressPINManager.setDuressPIN(decoyPIN)
        } else {
            try? duressPINManager.clearDuressPIN()
        }
        lockObject.withLock {
            _failedPINAttempts = 0
            _lockoutUntil = nil
        }
    }

    public func remainingLockoutSeconds() -> TimeInterval {
        lockObject.withLock {
            guard let until = _lockoutUntil else { return 0 }
            return max(0, until.timeIntervalSince(now()))
        }
    }

    public func setOnLockHandler(_ handler: (@Sendable () -> Void)?) {
        lockObject.withLock {
            _onLockHandler = handler
        }
    }

    public func unlockWithBiometrics(reason: String = "Unlock Secret Vault") async -> VaultAuthOutcome {
        guard biometrics.canEvaluateBiometrics() else {
            return .denied
        }

        let (startGeneration, requestID): (UInt64, UInt64) = lockObject.withLock {
            _latestBiometricRequestID &+= 1
            return (_lockGeneration, _latestBiometricRequestID)
        }

        let authenticated: Bool
        do {
            authenticated = try await biometrics.evaluate(reason: reason)
        } catch {
            return .denied
        }

        guard authenticated else {
            return .denied
        }

        guard let grant = issueGrantIfBiometricRequestIsCurrent(
            scope: .real,
            expectedGeneration: startGeneration,
            expectedRequestID: requestID
        ) else {
            return .denied
        }
        return .realVault(grant)
    }

    public func unlockWithPIN(_ pin: String) -> VaultAuthOutcome {
        let verification = duressPINManager.verify(pin: pin)
        switch verification {
        case .real:
            resetPINBackoff()
            return .realVault(issueGrant(scope: .real))
        case .decoy:
            resetPINBackoff()
            return .decoyVault(issueGrant(scope: .decoy))
        case .invalid:
            return .denied
        }
    }

    public func unlockWithPINEnforcingBackoff(_ pin: String) -> (outcome: VaultAuthOutcome, retryAfter: TimeInterval) {
        let remaining = remainingLockoutSeconds()
        if remaining > 0 {
            return (.denied, remaining)
        }
        let outcome = unlockWithPIN(pin)
        if case .denied = outcome {
            let delay = recordFailedPINAttempt()
            return (.denied, delay)
        }
        return (outcome, 0)
    }

    private func resetPINBackoff() {
        lockObject.withLock {
            _failedPINAttempts = 0
            _lockoutUntil = nil
        }
    }

    private func recordFailedPINAttempt() -> TimeInterval {
        let schedule: [TimeInterval] = [5, 15, 30, 60, 300]
        return lockObject.withLock {
            _failedPINAttempts += 1
            guard _failedPINAttempts >= 3 else { return 0 }
            let idx = min(_failedPINAttempts - 3, schedule.count - 1)
            let delay = schedule[idx]
            _lockoutUntil = now().addingTimeInterval(delay)
            return delay
        }
    }

    public func lock() {
        let handler: (@Sendable () -> Void)? = lockObject.withLock {
            _lockGeneration &+= 1
            _activeGrant?.invalidate()
            _activeGrant = nil
            _cachedMasterKey?.zeroize()
            _cachedMasterKey = nil
            autoLockTimer.reset()
            return _onLockHandler
        }
        handler?()
    }

    public func setAutoLockInterval(_ interval: AutoLockInterval) {
        autoLockTimer.setInterval(interval)
    }

    public func recordUserActivity() {
        autoLockTimer.recordActivity()
    }

    public func handleAppDidEnterBackground() {
        autoLockTimer.recordBackgroundEntry()
        if autoLockTimer.interval == .immediate {
            lock()
        } else {
            _ = checkAutoLockIfNeeded()
        }
    }

    @discardableResult
    public func checkAutoLockIfNeeded() -> Bool {
        let shouldLock = lockObject.withLock {
            guard let grant = _activeGrant, grant.isValid else {
                return false
            }
            return autoLockTimer.hasExpired()
        }
        if shouldLock {
            lock()
            return true
        }
        return false
    }

    public func ensureMasterKey(for grant: VaultAccessGrant) throws -> ZeroizableData {
        guard grant.isValid else {
            throw VaultSessionError.invalidGrant
        }

        let account = grant.scope == .real ? Self.rootKeyAccount : Self.decoyKeyAccount
        let requireBiometry = (grant.scope == .real)

        if let existingCached = try cachedMasterKeyCopy(for: grant) {
            return existingCached
        }

        return try keyProvisionLock.withLock {
            if let existingCached = try cachedMasterKeyCopy(for: grant) {
                return existingCached
            }

            if var existing = try keychain.loadRootKey(account: account) {
                defer { MemoryZeroizer.zeroize(&existing) }
                guard existing.count == VaultCrypto.keyByteCount else {
                    throw VaultSessionError.keyGenerationFailed
                }
                return try cacheAndReturnMasterKey(from: existing, for: grant)
            }

            try verifyActiveGrant(grant)

            var generated = try crypto.randomBytes(count: VaultCrypto.keyByteCount)
            defer { MemoryZeroizer.zeroize(&generated) }
            try keychain.saveRootKey(generated, account: account, requireBiometry: requireBiometry)
            return try cacheAndReturnMasterKey(from: generated, for: grant)
        }
    }

    private func cachedMasterKeyCopy(for grant: VaultAccessGrant) throws -> ZeroizableData? {
        try lockObject.withLock {
            guard grant.isValid, let active = _activeGrant, active.id == grant.id, active.isValid else {
                throw VaultSessionError.invalidGrant
            }
            if let cached = _cachedMasterKey, !cached.isZeroized {
                var copy = try cached.copyData()
                defer { MemoryZeroizer.zeroize(&copy) }
                return ZeroizableData(data: copy)
            }
            return nil
        }
    }

    private func verifyActiveGrant(_ grant: VaultAccessGrant) throws {
        try lockObject.withLock {
            guard grant.isValid, let active = _activeGrant, active.id == grant.id, active.isValid else {
                throw VaultSessionError.invalidGrant
            }
        }
    }

    private func cacheAndReturnMasterKey(from keyData: Data, for grant: VaultAccessGrant) throws -> ZeroizableData {
        try lockObject.withLock {
            guard grant.isValid, let active = _activeGrant, active.id == grant.id, active.isValid else {
                throw VaultSessionError.invalidGrant
            }
            _cachedMasterKey?.zeroize()
            _cachedMasterKey = ZeroizableData(data: keyData)
            return ZeroizableData(data: keyData)
        }
    }

    private func issueGrant(scope: VaultScope) -> VaultAccessGrant {
        lockObject.withLock {
            issueGrantLocked(scope: scope)
        }
    }

    private func issueGrantIfBiometricRequestIsCurrent(
        scope: VaultScope,
        expectedGeneration: UInt64,
        expectedRequestID: UInt64
    ) -> VaultAccessGrant? {
        lockObject.withLock {
            guard _lockGeneration == expectedGeneration,
                  _latestBiometricRequestID == expectedRequestID else {
                return nil
            }
            return issueGrantLocked(scope: scope)
        }
    }

    private func issueGrantLocked(scope: VaultScope) -> VaultAccessGrant {
        _lockGeneration &+= 1
        _activeGrant?.invalidate()
        _cachedMasterKey?.zeroize()
        _cachedMasterKey = nil
        let grant = VaultAccessGrant(issuedAt: now(), scope: scope)
        _activeGrant = grant
        autoLockTimer.reset()
        autoLockTimer.recordActivity()
        return grant
    }
}
