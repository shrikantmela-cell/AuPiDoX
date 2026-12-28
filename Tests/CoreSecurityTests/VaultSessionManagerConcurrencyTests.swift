import Foundation
import XCTest
@testable import CoreSecurity

final class VaultSessionManagerConcurrencyTests: XCTestCase {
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
