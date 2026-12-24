import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif
#if canImport(Security)
import Security
#endif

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

/// Real Apple `LocalAuthentication` biometric authenticator (`Face ID` / `Touch ID`).
public struct LocalAuthenticationBiometrics: BiometricAuthenticating {
    public init() {}

    public func canEvaluateBiometrics() -> Bool {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        #else
        return false
        #endif
    }

    public func evaluate(reason: String) async throws -> Bool {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.localizedCancelTitle = "Use Vault PIN"
        return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        #else
        throw CoreSecurityError.biometricsUnavailable
        #endif
    }
}

/// Real Apple Keychain store using `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
public struct SecurityKeychainStore: KeychainStoring {
    private let service: String

    public init(service: String = "com.aupidox.app.vault") {
        self.service = service
    }

    public func saveRootKey(_ key: Data, account: String, requireBiometry: Bool) throws {
        #if canImport(Security)
        try deleteRootKey(account: account)
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: key
        ]
        if requireBiometry {
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                .biometryCurrentSet,
                &error
            ) else {
                throw CoreSecurityError.keychainFailure(errSecParam)
            }
            query[kSecAttrAccessControl as String] = access
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw CoreSecurityError.keychainFailure(status)
        }
        #else
        throw CoreSecurityError.keychainFailure(-1)
        #endif
    }

    public func loadRootKey(account: String) throws -> Data? {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw CoreSecurityError.keychainFailure(status)
        }
        return result as? Data
        #else
        throw CoreSecurityError.keychainFailure(-1)
        #endif
    }

    public func deleteRootKey(account: String) throws {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CoreSecurityError.keychainFailure(status)
        }
        #else
        throw CoreSecurityError.keychainFailure(-1)
        #endif
    }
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

/// Coordinates Vault unlock/lock lifecycle, salted PBKDF2 PIN auth, Duress/Decoy PIN routing,
/// exponential failed-PIN backoff, and configurable auto-lock timeout.
public actor VaultSessionManager {
    public static let defaultMaxFreeAttempts: Int = 3
    private static let backoffSchedule: [TimeInterval] = [5, 15, 30, 60, 300]

    private let biometrics: any BiometricAuthenticating
    private let now: @Sendable () -> Date
    private let crypto: any VaultCryptoProviding
    private let pinSalt: Data
    private let pinIterations: Int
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
        pinSalt: Data? = nil,
        pinIterations: Int = PlatformVaultCrypto.defaultPBKDF2Iterations,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.biometrics = biometrics
        self.crypto = crypto
        if let pinSalt, pinSalt.count >= PlatformVaultCrypto.minimumSaltBytes {
            self.pinSalt = pinSalt
        } else {
            self.pinSalt = (try? crypto.randomBytes(count: 32)) ?? Data(repeating: 0xA7, count: 32)
        }
        self.pinIterations = max(pinIterations, 10_000)
        self.now = now
    }

    public var currentSalt: Data {
        pinSalt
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
        self.realPINHash = try crypto.derivePasswordKey(
            password: "real|\(realPIN)",
            salt: pinSalt,
            iterations: pinIterations
        )
        if let decoyPIN, !decoyPIN.isEmpty, decoyPIN != realPIN {
            self.decoyPINHash = try crypto.derivePasswordKey(
                password: "decoy|\(decoyPIN)",
                salt: pinSalt,
                iterations: pinIterations
            )
        } else {
            self.decoyPINHash = nil
        }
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
        let currentTime = now()
        if let lockoutUntil, currentTime < lockoutUntil {
            let remaining = lockoutUntil.timeIntervalSince(currentTime)
            return .rateLimited(retryAfter: max(remaining, 0))
        }

        let realCandidate = try crypto.derivePasswordKey(
            password: "real|\(pin)",
            salt: pinSalt,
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
            salt: pinSalt,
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
