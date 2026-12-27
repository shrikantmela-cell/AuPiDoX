import Foundation
import CoreSecurity

/// Deterministic injectable clock for testing timed AutoLock and ClipboardGuard expiration.
public final class OpaqueTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    public init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    public func now() -> Date {
        lock.withLock { current }
    }

    public func advance(by seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
        }
    }
}

/// Opaque-box Sendable Keychain double conforming strictly to CoreSecurity.KeychainStoring.
public final class OpaqueMockKeychainStore: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]
    private var biometryFlags: [String: Bool] = [:]
    public private(set) var lastBiometryRequirement: Bool?

    public init() {}

    public func saveRootKey(_ key: Data, account: String, requireBiometry: Bool) throws {
        lock.withLock {
            storage[account] = key
            biometryFlags[account] = requireBiometry
            lastBiometryRequirement = requireBiometry
        }
    }

    public func loadRootKey(account: String, context: AnyObject?) throws -> Data? {
        lock.withLock {
            storage[account]
        }
    }

    public func deleteRootKey(account: String) throws {
        lock.withLock {
            storage.removeValue(forKey: account)
            biometryFlags.removeValue(forKey: account)
        }
    }

    public func biometryRequirement(for account: String) -> Bool? {
        lock.withLock {
            biometryFlags[account]
        }
    }
}

/// Opaque-box Sendable Biometrics double conforming strictly to CoreSecurity.BiometricAuthenticating.
public final class OpaqueMockBiometrics: BiometricAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var available: Bool
    private var shouldSucceed: Bool

    public init(available: Bool = true, shouldSucceed: Bool = true) {
        self.available = available
        self.shouldSucceed = shouldSucceed
    }

    public var availableBiometryKind: BiometryKind {
        canEvaluateBiometrics() ? .faceID : .none
    }

    public func setBehavior(available: Bool, shouldSucceed: Bool) {
        lock.withLock {
            self.available = available
            self.shouldSucceed = shouldSucceed
        }
    }

    public func canEvaluateBiometrics() -> Bool {
        lock.withLock { available }
    }

    public func evaluate(reason: String) async throws -> Bool {
        lock.withLock { available && shouldSucceed }
    }
}

/// Cross-platform PasteboardProviding double for verifying 30s expiration and changeCount checks.
public final class OpaqueMockPasteboard: PasteboardProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _changeCount: Int = 0
    private var _string: String?
    public private(set) var lastExpirationDate: Date?
    public private(set) var setStringCallCount: Int = 0

    public init(initialString: String? = nil) {
        self._string = initialString
    }

    public var changeCount: Int {
        lock.withLock { _changeCount }
    }

    public var string: String? {
        get { lock.withLock { _string } }
        set {
            lock.withLock {
                _string = newValue
                _changeCount += 1
            }
        }
    }

    public func setString(_ string: String, expirationDate: Date?) {
        lock.withLock {
            _string = string
            lastExpirationDate = expirationDate
            _changeCount += 1
            setStringCallCount += 1
        }
    }
}

public enum OpaqueSecurityFactory {
    public static func makeSession(
        realPIN: String,
        duressPIN: String? = nil,
        biometricsAvailable: Bool = true,
        biometricsSucceed: Bool = true,
        interval: AutoLockInterval = .immediate,
        clock: OpaqueTestClock = OpaqueTestClock(),
        iterations: Int = 1_000
    ) throws -> (
        manager: VaultSessionManager,
        keychain: OpaqueMockKeychainStore,
        biometrics: OpaqueMockBiometrics,
        pinManager: DuressPINManager
    ) {
        let keychain = OpaqueMockKeychainStore()
        let biometrics = OpaqueMockBiometrics(available: biometricsAvailable, shouldSucceed: biometricsSucceed)
        let pinManager = DuressPINManager(crypto: VaultCrypto(), keychain: keychain, iterations: iterations)
        try pinManager.setRealPIN(realPIN)
        if let duressPIN {
            try pinManager.setDuressPIN(duressPIN)
        }
        let timer = AutoLockTimer(interval: interval, now: clock.now)
        let manager = VaultSessionManager(
            crypto: VaultCrypto(),
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager,
            autoLockTimer: timer,
            now: clock.now
        )
        return (manager, keychain, biometrics, pinManager)
    }
}

public enum OpaqueProbeHelper {
    public static func makeTempDirectory(prefix: String = "MiVaultE2E_") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Scans the main SQLite database file plus its -wal and -shm sidecars for raw UTF-8 token leakage.
    public static func scanSQLiteFileForASCII(_ token: String, at dbURL: URL) throws -> Bool {
        guard let needle = token.data(using: .utf8), !needle.isEmpty else { return false }
        let candidates = [
            dbURL,
            URL(fileURLWithPath: dbURL.path + "-wal"),
            URL(fileURLWithPath: dbURL.path + "-shm"),
        ]
        for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
            let data = try Data(contentsOf: candidate)
            if data.range(of: needle) != nil {
                return true
            }
        }
        return false
    }

    /// Loads per-case probe_params forwarded by run_e2e.py / swift_bridge.py via MIVAULT_E2E_PARAMS_FILE.
    public static func loadSpecParams() -> [String: [String: Any]] {
        let env = ProcessInfo.processInfo.environment
        let rawData: Data?
        if let filePath = env["MIVAULT_E2E_PARAMS_FILE"], !filePath.isEmpty {
            rawData = try? Data(contentsOf: URL(fileURLWithPath: filePath))
        } else if let jsonStr = env["MIVAULT_E2E_PARAMS_JSON"], !jsonStr.isEmpty {
            rawData = jsonStr.data(using: .utf8)
        } else {
            rawData = nil
        }
        guard let data = rawData,
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            return [:]
        }
        return decoded
    }

    public static func specStringParam(_ caseID: String, key: String) -> String? {
        loadSpecParams()[caseID]?[key] as? String
    }

    public static func specDoubleParam(_ caseID: String, key: String) -> Double? {
        if let d = loadSpecParams()[caseID]?[key] as? Double { return d }
        if let i = loadSpecParams()[caseID]?[key] as? Int { return Double(i) }
        return nil
    }

    public static func specBoolParam(_ caseID: String, key: String) -> Bool? {
        loadSpecParams()[caseID]?[key] as? Bool
    }
}
