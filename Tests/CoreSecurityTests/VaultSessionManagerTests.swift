import Foundation
import XCTest
@testable import CoreSecurity

final class VaultSessionManagerTests: XCTestCase {
    func testBiometricUnlockAndLockInvalidatesAllGrantCopies() async throws {
        let clock = MutableTestClock()
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: true, result: .success(true))
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        let timer = AutoLockTimer(interval: .immediate, now: clock.now)
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager,
            autoLockTimer: timer,
            now: clock.now
        )

        final class FlagBox: @unchecked Sendable {
            var locked = false
        }
        let flag = FlagBox()
        session.setOnLockHandler { flag.locked = true }

        let outcome = await session.unlockWithBiometrics()
        guard case .realVault(let grantCopy1) = outcome else {
            return XCTFail("Expected .realVault")
        }
        let grantCopy2 = grantCopy1
        XCTAssertTrue(session.isUnlocked)
        XCTAssertTrue(grantCopy1.isValid)
        XCTAssertTrue(grantCopy2.isValid)

        let masterKey = try session.ensureMasterKey(for: grantCopy1)
        XCTAssertEqual(masterKey.count, 32)
        XCTAssertEqual(keychain.requiresBiometry(for: VaultSessionManager.rootKeyAccount), true)

        session.lock()
        XCTAssertTrue(flag.locked)
        XCTAssertFalse(session.isUnlocked)
        XCTAssertNil(session.activeGrant)
        XCTAssertFalse(grantCopy1.isValid)
        XCTAssertFalse(grantCopy2.isValid)

        XCTAssertThrowsError(try session.ensureMasterKey(for: grantCopy1)) { error in
            XCTAssertEqual(error as? VaultSessionError, .invalidGrant)
        }
    }

    func testBiometricFailureAndCancellationDenyAccess() async {
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: true, result: .failure(BiometricAuthError.userCancel))
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )

        if case .denied = await session.unlockWithBiometrics() {
            XCTAssertFalse(session.isUnlocked)
        } else {
            XCTFail("Expected .denied on user cancel")
        }

        biometrics.setResponse(canEvaluate: false, result: .success(true))
        if case .denied = await session.unlockWithBiometrics() {
            XCTAssertFalse(session.isUnlocked)
        } else {
            XCTFail("Expected .denied when biometrics unavailable")
        }
    }

    func testRealAndDecoyPINUnlockUseIsolatedMasterKeys() throws {
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: false)
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        try pinManager.setRealPIN("2580")
        try pinManager.setDuressPIN("9110")

        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )

        // Wrong PIN
        if case .denied = session.unlockWithPIN("0000") {
            XCTAssertFalse(session.isUnlocked)
        } else {
            XCTFail("Expected .denied")
        }

        // Real PIN
        guard case .realVault(let realGrant) = session.unlockWithPIN("2580") else {
            return XCTFail("Expected .realVault")
        }
        let realKey = try session.ensureMasterKey(for: realGrant).copyData()
        XCTAssertEqual(realKey.count, 32)
        session.lock()
        XCTAssertFalse(realGrant.isValid)

        // Decoy PIN
        guard case .decoyVault(let decoyGrant) = session.unlockWithPIN("9110") else {
            return XCTFail("Expected .decoyVault")
        }
        let decoyKey = try session.ensureMasterKey(for: decoyGrant).copyData()
        XCTAssertEqual(decoyKey.count, 32)
        XCTAssertNotEqual(realKey, decoyKey)
        XCTAssertEqual(keychain.requiresBiometry(for: VaultSessionManager.decoyKeyAccount), false)
    }

    func testAutoLockIntervals() throws {
        let clock = MutableTestClock()
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth()
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        try pinManager.setRealPIN("1357")

        let timer = AutoLockTimer(interval: .immediate, now: clock.now)
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager,
            autoLockTimer: timer,
            now: clock.now
        )

        // Immediate mode locks on background entry
        guard case .realVault(let grant1) = session.unlockWithPIN("1357") else {
            return XCTFail("Expected .realVault")
        }
        XCTAssertFalse(session.checkAutoLockIfNeeded())
        XCTAssertTrue(grant1.isValid)
        session.handleAppDidEnterBackground()
        XCTAssertFalse(grant1.isValid)
        XCTAssertFalse(session.isUnlocked)

        // Timed intervals: 30s, 1m, 5m
        for interval in [AutoLockInterval.thirtySeconds, .oneMinute, .fiveMinutes] {
            session.setAutoLockInterval(interval)
            guard case .realVault(let grant) = session.unlockWithPIN("1357") else {
                return XCTFail("Expected .realVault")
            }

            clock.advance(by: interval.rawValue - 1)
            XCTAssertFalse(session.checkAutoLockIfNeeded())
            XCTAssertTrue(grant.isValid)

            // Activity resets the window
            session.recordUserActivity()
            clock.advance(by: interval.rawValue - 1)
            XCTAssertFalse(session.checkAutoLockIfNeeded())
            XCTAssertTrue(grant.isValid)

            // Reaching interval locks and invalidates grant
            clock.advance(by: 1)
            XCTAssertTrue(session.checkAutoLockIfNeeded())
            XCTAssertFalse(grant.isValid)
            XCTAssertFalse(session.isUnlocked)
        }
    }

    func testBiometricUnlockInterruptedByLockReturnsDenied() async {
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: true, result: .success(true))
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )

        biometrics.setSuspendOnEvaluate(true)
        let unlockTask = Task {
            await session.unlockWithBiometrics()
        }

        await biometrics.waitUntilEvaluateStarted()
        session.lock()
        biometrics.resumeEvaluate(with: .success(true))

        let outcome = await unlockTask.value
        if case .denied = outcome {
            XCTAssertFalse(session.isUnlocked)
            XCTAssertNil(session.activeGrant)
        } else {
            XCTFail("Expected .denied when lock() interrupted biometric evaluation")
        }

        // Subsequent normal biometric unlock succeeds
        biometrics.setSuspendOnEvaluate(false)
        let retryOutcome = await session.unlockWithBiometrics()
        if case .realVault(let grant) = retryOutcome {
            XCTAssertTrue(session.isUnlocked)
            XCTAssertTrue(grant.isValid)
        } else {
            XCTFail("Expected .realVault on subsequent biometric unlock")
        }
    }

    func testBiometricUnlockInterruptedByImmediateBackgroundingReturnsDenied() async {
        let clock = MutableTestClock()
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: true, result: .success(true))
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        let timer = AutoLockTimer(interval: .immediate, now: clock.now)
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager,
            autoLockTimer: timer,
            now: clock.now
        )

        biometrics.setSuspendOnEvaluate(true)
        let unlockTask = Task {
            await session.unlockWithBiometrics()
        }

        await biometrics.waitUntilEvaluateStarted()
        session.handleAppDidEnterBackground()
        biometrics.resumeEvaluate(with: .success(true))

        let outcome = await unlockTask.value
        if case .denied = outcome {
            XCTAssertFalse(session.isUnlocked)
            XCTAssertNil(session.activeGrant)
        } else {
            XCTFail("Expected .denied when immediate backgrounding interrupted biometric evaluation")
        }
    }

    func testConcurrentEnsureMasterKeyProvisionsSingleKeyOnFreshVault() throws {
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: false)
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        try pinManager.setRealPIN("2580")
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )

        guard case .realVault(let grant) = session.unlockWithPIN("2580") else {
            return XCTFail("Expected .realVault")
        }

        let firstLoadEntered = DispatchSemaphore(value: 0)
        let allowLoadContinue = DispatchSemaphore(value: 0)
        keychain.setOnLoadHook { account in
            guard account == VaultSessionManager.rootKeyAccount else { return }
            firstLoadEntered.signal()
            allowLoadContinue.wait()
        }

        final class ResultsBox: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [Result<Data, Error>] = []
            func append(_ item: Result<Data, Error>) { lock.withLock { items.append(item) } }
            func snapshot() -> [Result<Data, Error>] { lock.withLock { items } }
        }

        let box = ResultsBox()
        let startBarrier = DispatchGroup()
        let completionGroup = DispatchGroup()
        for _ in 0..<4 {
            startBarrier.enter()
            completionGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                startBarrier.leave()
                startBarrier.wait()
                box.append(Result { try session.ensureMasterKey(for: grant).copyData() })
                completionGroup.leave()
            }
        }

        firstLoadEntered.wait()
        Thread.sleep(forTimeInterval: 0.02)
        keychain.setOnLoadHook(nil)
        allowLoadContinue.signal()
        completionGroup.wait()

        let keys = try box.snapshot().map { try $0.get() }
        XCTAssertEqual(keys.count, 4)
        XCTAssertEqual(Set(keys).count, 1)
        XCTAssertEqual(keys.first?.count, 32)
        XCTAssertEqual(keychain.saveCount(for: VaultSessionManager.rootKeyAccount), 1)
        XCTAssertEqual(keychain.loadCount(for: VaultSessionManager.rootKeyAccount), 1)
    }

    func testLockDoesNotDeadlockWhileEnsureMasterKeyLoadsFromKeychain() throws {
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: false)
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        try pinManager.setRealPIN("2580")
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )

        guard case .realVault(let grant) = session.unlockWithPIN("2580") else {
            return XCTFail("Expected .realVault")
        }

        let firstLoadEntered = DispatchSemaphore(value: 0)
        let allowLoadContinue = DispatchSemaphore(value: 0)
        keychain.setOnLoadHook { account in
            guard account == VaultSessionManager.rootKeyAccount else { return }
            firstLoadEntered.signal()
            allowLoadContinue.wait()
        }

        final class OutcomeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Result<Data, Error>?
            func set(_ item: Result<Data, Error>) { lock.withLock { value = item } }
            func get() -> Result<Data, Error>? { lock.withLock { value } }
        }

        let box = OutcomeBox()
        let done = DispatchGroup()
        done.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            box.set(Result { try session.ensureMasterKey(for: grant).copyData() })
            done.leave()
        }

        firstLoadEntered.wait()
        session.lock()
        XCTAssertFalse(session.isUnlocked)
        XCTAssertFalse(grant.isValid)
        allowLoadContinue.signal()
        done.wait()

        let finalResult = try XCTUnwrap(box.get())
        XCTAssertThrowsError(try finalResult.get()) { error in
            XCTAssertEqual(error as? VaultSessionError, .invalidGrant)
        }
        XCTAssertEqual(keychain.saveCount(for: VaultSessionManager.rootKeyAccount), 0)
    }

    func testStaleBiometricUnlockDoesNotInvalidateDuressPINUnlock() async throws {
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: true, result: .success(true))
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        try pinManager.setRealPIN("2580")
        try pinManager.setDuressPIN("9110")
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )

        biometrics.setSuspendOnEvaluate(true)
        let bioTask = Task {
            await session.unlockWithBiometrics()
        }
        await biometrics.waitUntilEvaluateStarted(callCount: 1)

        guard case .decoyVault(let decoyGrant) = session.unlockWithPIN("9110") else {
            return XCTFail("Expected .decoyVault")
        }

        XCTAssertTrue(biometrics.resumeEvaluate(at: 0, with: .success(true)))
        let bioOutcome = await bioTask.value
        if case .denied = bioOutcome {
            XCTAssertTrue(decoyGrant.isValid)
            XCTAssertTrue(session.isUnlocked)
            XCTAssertEqual(session.activeGrant?.id, decoyGrant.id)
            XCTAssertEqual(try session.ensureMasterKey(for: decoyGrant).count, 32)
        } else {
            XCTFail("Expected stale biometric unlock to return .denied")
        }
    }

    func testOverlappingBiometricsSecondFinishesFirstDeniesStaleFirst() async {
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: true, result: .success(true))
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )

        biometrics.setSuspendOnEvaluate(true)
        let firstTask = Task { await session.unlockWithBiometrics() }
        await biometrics.waitUntilEvaluateStarted(callCount: 1)
        let secondTask = Task { await session.unlockWithBiometrics() }
        await biometrics.waitUntilEvaluateStarted(callCount: 2)

        XCTAssertTrue(biometrics.resumeEvaluate(at: 1, with: .success(true)))
        guard case .realVault(let grant2) = await secondTask.value else {
            return XCTFail("Expected second biometric call to return .realVault")
        }

        XCTAssertTrue(biometrics.resumeEvaluate(at: 0, with: .success(true)))
        if case .denied = await firstTask.value {
            XCTAssertTrue(grant2.isValid)
            XCTAssertTrue(session.isUnlocked)
            XCTAssertEqual(session.activeGrant?.id, grant2.id)
        } else {
            XCTFail("Expected first stale biometric call to return .denied")
        }
    }

    func testOverlappingBiometricsFirstFinishesFirstSupersedesStaleFirst() async {
        let keychain = InMemoryKeychainStore()
        let biometrics = MockBiometricAuth(canEvaluate: true, result: .success(true))
        let pinManager = DuressPINManager(keychain: keychain, iterations: 1000)
        let session = VaultSessionManager(
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )

        biometrics.setSuspendOnEvaluate(true)
        let firstTask = Task { await session.unlockWithBiometrics() }
        await biometrics.waitUntilEvaluateStarted(callCount: 1)
        let secondTask = Task { await session.unlockWithBiometrics() }
        await biometrics.waitUntilEvaluateStarted(callCount: 2)

        XCTAssertTrue(biometrics.resumeEvaluate(at: 0, with: .success(true)))
        if case .denied = await firstTask.value {
            XCTAssertFalse(session.isUnlocked)
        } else {
            XCTFail("Expected superseded first biometric call to return .denied")
        }

        XCTAssertTrue(biometrics.resumeEvaluate(at: 1, with: .success(true)))
        if case .realVault(let grant2) = await secondTask.value {
            XCTAssertTrue(grant2.isValid)
            XCTAssertTrue(session.isUnlocked)
            XCTAssertEqual(session.activeGrant?.id, grant2.id)
        } else {
            XCTFail("Expected latest biometric call to return .realVault")
        }
    }
}
