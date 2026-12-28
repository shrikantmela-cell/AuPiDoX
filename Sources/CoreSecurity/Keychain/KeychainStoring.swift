import Foundation
#if canImport(Security)
import Security
#endif
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

public enum KeychainError: Error, Sendable, Equatable {
    case invalidInput
    case unexpectedStatus(Int32)
    case itemNotFound
    case encodingFailed
}

public protocol KeychainStoring: Sendable {
    func saveRootKey(_ key: Data, account: String, requireBiometry: Bool) throws
    func loadRootKey(account: String, context: AnyObject?) throws -> Data?
    func deleteRootKey(account: String) throws
}

public typealias KeychainStoreProtocol = KeychainStoring

public extension KeychainStoring {
    func loadRootKey(account: String) throws -> Data? {
        try loadRootKey(account: account, context: nil)
    }
}

#if canImport(Security)
// swiftlint:disable:next no_unchecked_sendable_abuse
public final class SecurityKeychainStore: KeychainStoring, @unchecked Sendable {
    public let service: String
    public let accessGroup: String?

    public init(service: String = "com.aupidox.vault", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func saveRootKey(_ key: Data, account: String, requireBiometry: Bool) throws {
        guard !key.isEmpty, !account.isEmpty else {
            throw KeychainError.invalidInput
        }

        try deleteRootKey(account: account)

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: key
        ]

        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }

        if requireBiometry {
            var accessError: Unmanaged<CFError>?
            guard let accessControl = SecAccessControlCreateWithFlags(
                nil,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                .biometryCurrentSet,
                &accessError
            ) else {
                throw KeychainError.unexpectedStatus(errSecParam)
            }
            query[kSecAttrAccessControl as String] = accessControl
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public func loadRootKey(account: String, context: AnyObject?) throws -> Data? {
        guard !account.isEmpty else {
            throw KeychainError.invalidInput
        }

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }

        #if canImport(LocalAuthentication)
        if let laContext = context as? LAContext {
            query[kSecUseAuthenticationContext as String] = laContext
        }
        #endif

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data = item as? Data else {
            throw KeychainError.encodingFailed
        }
        return data
    }

    public func deleteRootKey(account: String) throws {
        guard !account.isEmpty else {
            throw KeychainError.invalidInput
        }

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
#endif
