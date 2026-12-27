import Foundation
import XCTest
@testable import CoreSecurity

final class DuressPINManagerTests: XCTestCase {
    func testRealAndDuressPINLifecycle() throws {
        let keychain = InMemoryKeychainStore()
        let manager = DuressPINManager(keychain: keychain, iterations: 1000)

        XCTAssertFalse(manager.hasRealPIN)
        XCTAssertFalse(manager.hasDuressPIN)
        XCTAssertEqual(manager.verify(pin: "1234"), .invalid)

        // Setting duress PIN before real PIN must fail
        XCTAssertThrowsError(try manager.setDuressPIN("9999")) { error in
            XCTAssertEqual(error as? DuressPINError, .realPINNotConfigured)
        }

        // Validation checks
        XCTAssertThrowsError(try manager.setRealPIN("")) { error in
            XCTAssertEqual(error as? DuressPINError, .emptyPIN)
        }
        XCTAssertThrowsError(try manager.setRealPIN("123")) { error in
            XCTAssertEqual(error as? DuressPINError, .pinTooShort(minimum: 4))
        }

        try manager.setRealPIN("2580")
        XCTAssertTrue(manager.hasRealPIN)
        XCTAssertFalse(manager.hasDuressPIN)
        XCTAssertEqual(manager.verify(pin: "2580"), .real)
        XCTAssertEqual(manager.verify(pin: "0000"), .invalid)
        XCTAssertEqual(manager.verify(pin: ""), .invalid)

        // Duress PIN matching real PIN must be rejected
        XCTAssertThrowsError(try manager.setDuressPIN("2580")) { error in
            XCTAssertEqual(error as? DuressPINError, .duressMatchesRealPIN)
        }

        try manager.setDuressPIN("9110")
        XCTAssertTrue(manager.hasDuressPIN)
        XCTAssertEqual(manager.verify(pin: "2580"), .real)
        XCTAssertEqual(manager.verify(pin: "9110"), .decoy)
        XCTAssertEqual(manager.verify(pin: "7777"), .invalid)

        try manager.clearDuressPIN()
        XCTAssertFalse(manager.hasDuressPIN)
        XCTAssertEqual(manager.verify(pin: "9110"), .invalid)
        XCTAssertEqual(manager.verify(pin: "2580"), .real)
    }

    func testStoredVerifierUsesSaltedPBKDF2WithoutPlaintextPIN() throws {
        let keychain = InMemoryKeychainStore()
        let manager = DuressPINManager(keychain: keychain, iterations: 1000)

        try manager.setRealPIN("258019")
        let storedData = try XCTUnwrap(try keychain.loadRootKey(account: DuressPINManager.realAccount))
        let storedString = String(data: storedData, encoding: .utf8) ?? ""
        XCTAssertFalse(storedString.contains("258019"))

        let decoded = try JSONDecoder().decode(PINVerifierRecord.self, from: storedData)
        XCTAssertEqual(decoded.salt.count, 32)
        XCTAssertEqual(decoded.digest.count, 32)
        XCTAssertEqual(decoded.iterations, 1000)

        let recomputed = try VaultCrypto().pbkdf2SHA256(
            password: Data("258019".utf8),
            salt: decoded.salt,
            iterations: decoded.iterations,
            keyByteCount: 32
        )
        XCTAssertEqual(recomputed, decoded.digest)
    }

    func testUpdatingRealPINToMatchExistingDuressPINIsRejected() throws {
        let keychain = InMemoryKeychainStore()
        let manager = DuressPINManager(keychain: keychain, iterations: 1000)

        try manager.setRealPIN("2580")
        try manager.setDuressPIN("9110")

        XCTAssertThrowsError(try manager.setRealPIN("9110")) { error in
            XCTAssertEqual(error as? DuressPINError, .duressMatchesRealPIN)
        }

        // Real PIN must remain unchanged and distinct from duress PIN
        XCTAssertEqual(manager.verify(pin: "2580"), .real)
        XCTAssertEqual(manager.verify(pin: "9110"), .decoy)

        // Updating real PIN to a non-colliding PIN succeeds
        try manager.setRealPIN("1357")
        XCTAssertEqual(manager.verify(pin: "1357"), .real)
        XCTAssertEqual(manager.verify(pin: "2580"), .invalid)
        XCTAssertEqual(manager.verify(pin: "9110"), .decoy)

        // Once duress PIN is cleared, its previous value can be used as real PIN
        try manager.clearDuressPIN()
        try manager.setRealPIN("9110")
        XCTAssertEqual(manager.verify(pin: "9110"), .real)
    }

    func testConcurrentPINUpdatesPreventRealAndDuressCollision() async throws {
        let keychain = InMemoryKeychainStore()
        let manager = DuressPINManager(keychain: keychain, iterations: 200)
        try manager.setRealPIN("2580")
        try manager.setDuressPIN("9110")

        for round in 0..<16 {
            let candidateA = round.isMultiple(of: 2) ? "2580" : "9110"
            let candidateB = round.isMultiple(of: 2) ? "9110" : "2580"

            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    do {
                        try manager.setRealPIN(candidateA)
                    } catch DuressPINError.duressMatchesRealPIN {
                        // Expected when racing with decoy slot
                    }
                }
                group.addTask {
                    do {
                        try manager.setDuressPIN(candidateB)
                    } catch DuressPINError.duressMatchesRealPIN {
                        // Expected when racing with real slot
                    }
                }
                try await group.waitForAll()
            }

            let res2580 = manager.verify(pin: "2580")
            let res9110 = manager.verify(pin: "9110")
            XCTAssertNotEqual(res2580, .invalid)
            XCTAssertNotEqual(res9110, .invalid)
            XCTAssertNotEqual(res2580, res9110, "Real and duress PINs must never collide")
        }
    }

    func testCorruptedKeychainRecordsFailClosedAndRecoverCleanly() throws {
        let keychain = InMemoryKeychainStore()
        let manager = DuressPINManager(keychain: keychain, iterations: 1000)

        try keychain.saveRootKey(
            Data("corrupted-real".utf8),
            account: DuressPINManager.realAccount,
            requireBiometry: false
        )
        XCTAssertFalse(manager.hasRealPIN)
        XCTAssertEqual(manager.verify(pin: "2580"), .invalid)
        XCTAssertThrowsError(try manager.setDuressPIN("9110")) { error in
            XCTAssertEqual(error as? DuressPINError, .realPINNotConfigured)
        }

        try manager.setRealPIN("2580")
        XCTAssertTrue(manager.hasRealPIN)
        XCTAssertEqual(manager.verify(pin: "2580"), .real)

        try keychain.saveRootKey(
            Data("{broken-decoy".utf8),
            account: DuressPINManager.decoyAccount,
            requireBiometry: false
        )
        XCTAssertFalse(manager.hasDuressPIN)
        XCTAssertEqual(manager.verify(pin: "2580"), .real)
        XCTAssertEqual(manager.verify(pin: "9110"), .invalid)

        try manager.setRealPIN("1357")
        XCTAssertEqual(manager.verify(pin: "1357"), .real)

        try manager.setDuressPIN("9110")
        XCTAssertTrue(manager.hasDuressPIN)
        XCTAssertEqual(manager.verify(pin: "9110"), .decoy)
    }
}
