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
