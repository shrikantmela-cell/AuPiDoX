import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

public enum BiometryKind: String, Sendable, Equatable {
    case none
    case faceID
    case touchID
    case opticID
}

public enum BiometricAuthError: Error, Sendable, Equatable {
    case notAvailable
    case userCancel
    case userFallback
    case biometryLockout
    case authenticationFailed
    case systemError(String)
}

public protocol BiometricAuthenticating: Sendable {
    var availableBiometryKind: BiometryKind { get }
    func canEvaluateBiometrics() -> Bool
    func evaluate(reason: String) async throws -> Bool
}

public typealias BiometricAuthProtocol = BiometricAuthenticating

#if canImport(LocalAuthentication)
// swiftlint:disable:next no_unchecked_sendable_abuse
public final class LocalAuthenticationBiometricAuth: BiometricAuthenticating, @unchecked Sendable {
    public init() {}

    public var availableBiometryKind: BiometryKind {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .faceID:
            return .faceID
        case .touchID:
            return .touchID
        case .opticID:
            return .opticID
        case .none:
            return .none
        @unknown default:
            return .none
        }
    }

    public func canEvaluateBiometrics() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    public func evaluate(reason: String) async throws -> Bool {
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &policyError) else {
            throw BiometricAuthError.notAvailable
        }

        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: reason
            )
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel:
                throw BiometricAuthError.userCancel
            case .userFallback:
                throw BiometricAuthError.userFallback
            case .biometryLockout:
                throw BiometricAuthError.biometryLockout
            case .authenticationFailed:
                throw BiometricAuthError.authenticationFailed
            case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
                throw BiometricAuthError.notAvailable
            default:
                throw BiometricAuthError.systemError(error.localizedDescription)
            }
        } catch {
            throw BiometricAuthError.systemError(error.localizedDescription)
        }
    }
}
#endif
