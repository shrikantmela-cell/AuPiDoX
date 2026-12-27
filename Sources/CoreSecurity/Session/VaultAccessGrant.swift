import Foundation

internal enum VaultScope: Sendable, Equatable {
    case real
    case decoy
}

// swiftlint:disable:next no_unchecked_sendable_abuse
internal final class GrantToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _isValid: Bool = true

    var isValid: Bool {
        lock.withLock { _isValid }
    }

    func invalidate() {
        lock.withLock {
            _isValid = false
        }
    }
}

public struct VaultAccessGrant: Sendable {
    public let id: UUID
    public let issuedAt: Date
    internal let scope: VaultScope
    private let token: GrantToken

    internal init(
        id: UUID = UUID(),
        issuedAt: Date = Date(),
        scope: VaultScope,
        token: GrantToken = GrantToken()
    ) {
        self.id = id
        self.issuedAt = issuedAt
        self.scope = scope
        self.token = token
    }

    public var isValid: Bool {
        token.isValid
    }

    public var isDecoy: Bool {
        scope == .decoy
    }

    internal func invalidate() {
        token.invalidate()
    }
}
