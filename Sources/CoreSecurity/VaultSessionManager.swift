import Foundation

/// Abstraction over Keychain storage (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly` on iOS).
public protocol KeychainStoring: Sendable {
    func saveRootKey(_ key: Data, account: String, requireBiometry: Bool) throws
    func loadRootKey(account: String) throws -> Data?
    func deleteRootKey(account: String) throws
}

/// Abstraction over `LocalAuthentication` biometric verification.
public protocol BiometricAuthenticating: Sendable {
    func canEvaluateBiometrics() -> Bool
    func evaluate(reason: String) async throws -> Bool
}

/// Pasteboard abstraction enabling deterministic tests for `ClipboardGuard`.
public protocol PasteboardWriting: Sendable {
    var changeCount: Int { get }
    func setString(_ value: String)
    func clear()
}

/// In-memory Keychain test double / fallback for non-Darwin environments.
public actor InMemoryKeychainStore: KeychainStoring {
    private var storage: [String: Data] = [:]

    public init() {}

    public nonisolated func saveRootKey(_ key: Data, account: String, requireBiometry: Bool) throws {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            await self.write(key, for: account)
            semaphore.signal()
        }
        semaphore.wait()
    }

    public nonisolated func loadRootKey(account: String) throws -> Data? {
        final class Box: @unchecked Sendable { var value: Data? }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            box.value = await self.read(for: account)
            semaphore.signal()
        }
        semaphore.wait()
        return box.value
    }

    public nonisolated func deleteRootKey(account: String) throws {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            await self.delete(for: account)
            semaphore.signal()
        }
        semaphore.wait()
    }

    private func write(_ key: Data, for account: String) {
        storage[account] = key
    }

    private func read(for account: String) -> Data? {
        storage[account]
    }

    private func delete(for account: String) {
        storage.removeValue(forKey: account)
    }
}

/// Coordinates Vault unlock/lock lifecycle, Duress/Decoy PIN routing, and auto-lock timeout.
public actor VaultSessionManager {
    private let biometrics: any BiometricAuthenticating
    private let now: @Sendable () -> Date
    private var realPINHash: Data?
    private var decoyPINHash: Data?
    private let crypto: any VaultCryptoProviding
    private let pinSalt: Data
    private var activeGrant: VaultAccessGrant?
    private var lastActivityAt: Date?
    private var autoLockInterval: VaultAutoLockInterval = .oneMinute

    public init(
        biometrics: any BiometricAuthenticating,
        crypto: any VaultCryptoProviding = PlatformVaultCrypto(),
        pinSalt: Data = Data("mivaultnotes.pin.salt.v1".utf8),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.biometrics = biometrics
        self.crypto = crypto
        self.pinSalt = pinSalt
        self.now = now
    }

    public var currentGrant: VaultAccessGrant? {
        activeGrant
    }

    public var isUnlocked: Bool {
        activeGrant != nil
    }

    public func configurePINs(realPIN: String, decoyPIN: String? = nil) throws {
        self.realPINHash = try crypto.deriveKey(
            rootKey: Data(realPIN.utf8),
            salt: pinSalt,
            info: Data("real-pin".utf8)
        )
        if let decoyPIN, !decoyPIN.isEmpty, decoyPIN != realPIN {
            self.decoyPINHash = try crypto.deriveKey(
                rootKey: Data(decoyPIN.utf8),
                salt: pinSalt,
                info: Data("decoy-pin".utf8)
            )
        } else {
            self.decoyPINHash = nil
        }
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

    public func unlockWithBiometrics(reason: String = "Unlock Secret Vault") async throws -> VaultAccessGrant {
        guard biometrics.canEvaluateBiometrics() else {
            throw CoreSecurityError.biometricsUnavailable
        }
        let authenticated = try await biometrics.evaluate(reason: reason)
        guard authenticated else {
            throw CoreSecurityError.authenticationFailed
        }
        let grant = VaultAccessGrant(isDecoy: false, issuedAt: now())
        activeGrant = grant
        lastActivityAt = grant.issuedAt
        return grant
    }

    public func unlockWithPIN(_ pin: String) throws -> VaultAuthOutcome {
        let candidate = try crypto.deriveKey(
            rootKey: Data(pin.utf8),
            salt: pinSalt,
            info: Data("real-pin".utf8)
        )
        if let realPINHash, constantTimeEquals(candidate, realPINHash) {
            let grant = VaultAccessGrant(isDecoy: false, issuedAt: now())
            activeGrant = grant
            lastActivityAt = grant.issuedAt
            return .realVault(grant)
        }
        let decoyCandidate = try crypto.deriveKey(
            rootKey: Data(pin.utf8),
            salt: pinSalt,
            info: Data("decoy-pin".utf8)
        )
        if let decoyPINHash, constantTimeEquals(decoyCandidate, decoyPINHash) {
            let grant = VaultAccessGrant(isDecoy: true, issuedAt: now())
            activeGrant = grant
            lastActivityAt = grant.issuedAt
            return .decoyVault(grant)
        }
        return .denied
    }

    public func validate(_ grant: VaultAccessGrant?) -> Bool {
        guard let grant, let activeGrant else { return false }
        return grant == activeGrant
    }

    public func lock() {
        activeGrant = nil
        lastActivityAt = nil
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
