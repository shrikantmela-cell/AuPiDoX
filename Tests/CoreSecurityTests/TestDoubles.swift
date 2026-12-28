import Foundation
@testable import CoreSecurity

internal enum HexCodec {
    static func data(from hex: String) -> Data {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(cleaned.count % 2 == 0, "Hex string must have even length")
        var bytes = [UInt8]()
        bytes.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let nextIndex = cleaned.index(index, offsetBy: 2)
            let byteString = cleaned[index..<nextIndex]
            guard let byte = UInt8(byteString, radix: 16) else {
                preconditionFailure("Invalid hex byte: \(byteString)")
            }
            bytes.append(byte)
            index = nextIndex
        }
        return Data(bytes)
    }

    static func hex(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

internal final class MutableTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
        }
    }
}

internal final class InMemoryKeychainStore: KeychainStoring, @unchecked Sendable {
    private struct Entry {
        let data: Data
        let requireBiometry: Bool
    }

    private let lock = NSLock()
    private var storage: [String: Entry] = [:]
    private var loadCounts: [String: Int] = [:]
    private var saveCounts: [String: Int] = [:]
    private var onLoadHook: (@Sendable (String) -> Void)?

    func saveRootKey(_ key: Data, account: String, requireBiometry: Bool) throws {
        guard !key.isEmpty, !account.isEmpty else {
            throw KeychainError.invalidInput
        }
        lock.withLock {
            saveCounts[account, default: 0] += 1
            storage[account] = Entry(data: key, requireBiometry: requireBiometry)
        }
    }

    func loadRootKey(account: String, context: AnyObject?) throws -> Data? {
        guard !account.isEmpty else {
            throw KeychainError.invalidInput
        }
        let hook: (@Sendable (String) -> Void)? = lock.withLock {
            loadCounts[account, default: 0] += 1
            return onLoadHook
        }
        hook?(account)
        return lock.withLock {
            storage[account]?.data
        }
    }

    func deleteRootKey(account: String) throws {
        guard !account.isEmpty else {
            throw KeychainError.invalidInput
        }
        _ = lock.withLock {
            storage.removeValue(forKey: account)
        }
    }

    func requiresBiometry(for account: String) -> Bool? {
        lock.withLock {
            storage[account]?.requireBiometry
        }
    }

    func setOnLoadHook(_ hook: (@Sendable (String) -> Void)?) {
        lock.withLock {
            onLoadHook = hook
        }
    }

    func loadCount(for account: String) -> Int {
        lock.withLock { loadCounts[account, default: 0] }
    }

    func saveCount(for account: String) -> Int {
        lock.withLock { saveCounts[account, default: 0] }
    }
}

internal final class MockBiometricAuth: BiometricAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var _canEvaluate: Bool
    private var _result: Result<Bool, Error>
    private var _kind: BiometryKind
    private var _suspendEvaluate: Bool = false
    private var evaluateStartedWaiters: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var pendingEvaluations: [Int: CheckedContinuation<Bool, Error>] = [:]
    private var pendingOrder: [Int] = []
    private var nextPendingIndex: Int = 0
    private var _suspendedCallCount: Int = 0
    private(set) var evaluateCallCount: Int = 0

    init(
        canEvaluate: Bool = true,
        kind: BiometryKind = .faceID,
        result: Result<Bool, Error> = .success(true)
    ) {
        self._canEvaluate = canEvaluate
        self._kind = kind
        self._result = result
    }

    var availableBiometryKind: BiometryKind {
        lock.withLock { _kind }
    }

    func canEvaluateBiometrics() -> Bool {
        lock.withLock { _canEvaluate }
    }

    func setResponse(canEvaluate: Bool? = nil, result: Result<Bool, Error>? = nil) {
        lock.withLock {
            if let canEvaluate { _canEvaluate = canEvaluate }
            if let result { _result = result }
        }
    }

    func setSuspendOnEvaluate(_ suspend: Bool) {
        lock.withLock {
            _suspendEvaluate = suspend
        }
    }

    func waitUntilEvaluateStarted() async {
        let target: Int? = lock.withLock {
            pendingOrder.isEmpty ? (_suspendedCallCount + 1) : nil
        }
        if let target {
            await waitUntilEvaluateStarted(callCount: target)
        }
    }

    func waitUntilEvaluateStarted(callCount targetCount: Int) async {
        await withCheckedContinuation { continuation in
            let shouldResumeImmediately: Bool = lock.withLock {
                if _suspendedCallCount >= targetCount {
                    return true
                }
                evaluateStartedWaiters.append((targetCount: targetCount, continuation: continuation))
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
    }

    func resumeEvaluate(with result: Result<Bool, Error>) {
        let continuation: CheckedContinuation<Bool, Error>? = lock.withLock {
            guard !pendingOrder.isEmpty else { return nil }
            let firstIndex = pendingOrder.removeFirst()
            return pendingEvaluations.removeValue(forKey: firstIndex)
        }
        continuation?.resume(with: result)
    }

    @discardableResult
    func resumeEvaluate(at index: Int, with result: Result<Bool, Error>) -> Bool {
        let continuation: CheckedContinuation<Bool, Error>? = lock.withLock {
            guard let pending = pendingEvaluations.removeValue(forKey: index) else {
                return nil
            }
            pendingOrder.removeAll { $0 == index }
            return pending
        }
        guard let continuation else {
            return false
        }
        continuation.resume(with: result)
        return true
    }

    func evaluate(reason: String) async throws -> Bool {
        let (shouldSuspend, immediateOutcome): (Bool, Result<Bool, Error>) = lock.withLock {
            evaluateCallCount += 1
            return (_suspendEvaluate, _result)
        }
        if !shouldSuspend {
            return try immediateOutcome.get()
        }
        return try await withCheckedThrowingContinuation { continuation in
            let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                let index = nextPendingIndex
                nextPendingIndex += 1
                _suspendedCallCount += 1
                pendingEvaluations[index] = continuation
                pendingOrder.append(index)

                var ready: [CheckedContinuation<Void, Never>] = []
                var remaining: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []
                for entry in evaluateStartedWaiters {
                    if _suspendedCallCount >= entry.targetCount {
                        ready.append(entry.continuation)
                    } else {
                        remaining.append(entry)
                    }
                }
                evaluateStartedWaiters = remaining
                return ready
            }
            for waiter in waiters {
                waiter.resume()
            }
        }
    }
}

internal final class InMemoryPasteboard: PasteboardProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _changeCount: Int = 0
    private var _string: String?
    private(set) var lastExpirationDate: Date?

    var changeCount: Int {
        lock.withLock { _changeCount }
    }

    var string: String? {
        get {
            lock.withLock { _string }
        }
        set {
            lock.withLock {
                _string = newValue
                _changeCount += 1
            }
        }
    }

    func setString(_ string: String, expirationDate: Date?) {
        lock.withLock {
            _string = string
            lastExpirationDate = expirationDate
            _changeCount += 1
        }
    }
}
