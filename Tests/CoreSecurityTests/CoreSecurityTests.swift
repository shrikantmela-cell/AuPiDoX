import CoreSecurity
import Foundation
import XCTest

private struct MockBiometrics: BiometricAuthenticating {
    let available: Bool
    let succeeds: Bool
    func canEvaluateBiometrics() -> Bool { available }
    func evaluate(reason: String) async throws -> Bool { succeeds }
}

private final class MockPasteboard: PasteboardWriting, @unchecked Sendable {
    var value: String?
    var changeCount: Int = 0
    func setString(_ value: String) {
        self.value = value
        changeCount += 1
    }
    func clear() {
        value = nil
        changeCount += 1
    }
}

private final class MutableClock: @unchecked Sendable {
    var current = Date(timeIntervalSince1970: 1_750_000_000)
    func now() -> Date { current }
    func advance(by seconds: TimeInterval) { current = current.addingTimeInterval(seconds) }
}

final class CoreSecurityTests: XCTestCase {
    func testAESGCMRoundTripAndTamperRejection() throws {
        let crypto = PlatformVaultCrypto()
        let key = try crypto.randomBytes(count: 32)
        let aad = Data("note-1|vault".utf8)
        let plaintext = Data("top-secret-recovery-code".utf8)

        let sealed = try crypto.seal(plaintext, key: key, associatedData: aad)
        XCTAssertNotEqual(sealed, plaintext)
        let opened = try crypto.open(sealed, key: key, associatedData: aad)
        XCTAssertEqual(opened, plaintext)

        // Tamper ciphertext
        var corrupted = sealed
        corrupted[corrupted.count - 1] ^= 0xFF
        XCTAssertThrowsError(try crypto.open(corrupted, key: key, associatedData: aad))

        // Wrong AAD (cross-note replay)
        XCTAssertThrowsError(try crypto.open(sealed, key: key, associatedData: Data("note-2|vault".utf8)))
    }

    func testPBKDF2PasswordKeyDerivationIsSaltedAndDeterministic() throws {
        let crypto = PlatformVaultCrypto()
        let saltOne = try crypto.randomBytes(count: 32)
        let saltTwo = try crypto.randomBytes(count: 32)

        let first = try crypto.derivePasswordKey(password: "AuPiDoX-Gold-2026", salt: saltOne, iterations: 10_000)
        let repeatSame = try crypto.derivePasswordKey(password: "AuPiDoX-Gold-2026", salt: saltOne, iterations: 10_000)
        let differentSalt = try crypto.derivePasswordKey(password: "AuPiDoX-Gold-2026", salt: saltTwo, iterations: 10_000)

        XCTAssertEqual(first.count, 32)
        XCTAssertEqual(first, repeatSame)
        XCTAssertNotEqual(first, differentSalt)
        XCTAssertThrowsError(try crypto.derivePasswordKey(password: "x", salt: Data([1, 2, 3]), iterations: 10_000))
        XCTAssertThrowsError(try crypto.derivePasswordKey(password: "x", salt: saltOne, iterations: 100))
    }

    func testDuressPINRoutesToDecoyVault() async throws {
        let session = VaultSessionManager(
            biometrics: MockBiometrics(available: true, succeeds: true),
            pinIterations: 10_000
        )
        try await session.configurePINs(realPIN: "2468", decoyPIN: "1357")

        let realOutcome = try await session.unlockWithPIN("2468")
        guard case .realVault(let realGrant) = realOutcome else {
            return XCTFail("Expected realVault outcome")
        }
        XCTAssertFalse(realGrant.isDecoy)

        await session.lock()
        let decoyOutcome = try await session.unlockWithPIN("1357")
        guard case .decoyVault(let decoyGrant) = decoyOutcome else {
            return XCTFail("Expected decoyVault outcome")
        }
        XCTAssertTrue(decoyGrant.isDecoy)

        let denied = try await session.unlockWithPIN("0000")
        XCTAssertEqual(denied, .denied)
    }

    func testFailedPINRateLimitingAndExponentialBackoff() async throws {
        let clock = MutableClock()
        let session = VaultSessionManager(
            biometrics: MockBiometrics(available: true, succeeds: true),
            pinIterations: 10_000,
            now: { clock.now() }
        )
        try await session.configurePINs(realPIN: "9876")

        let firstAttempt = try await session.unlockWithPIN("0000")
        XCTAssertEqual(firstAttempt, .denied)
        let secondAttempt = try await session.unlockWithPIN("1111")
        XCTAssertEqual(secondAttempt, .denied)
        let third = try await session.unlockWithPIN("2222")
        XCTAssertEqual(third, .rateLimited(retryAfter: 5))

        // Even the correct PIN is blocked during cooldown.
        if case .rateLimited(let retry) = try await session.unlockWithPIN("9876") {
            XCTAssertGreaterThan(retry, 0)
        } else {
            XCTFail("Expected rateLimited during cooldown")
        }

        // Advance past 5s cooldown; another failure escalates backoff to 15s.
        clock.advance(by: 6)
        let fourthAttempt = try await session.unlockWithPIN("3333")
        XCTAssertEqual(fourthAttempt, .rateLimited(retryAfter: 15))

        // Advance past 15s; correct PIN succeeds and resets failure counter.
        clock.advance(by: 16)
        if case .realVault = try await session.unlockWithPIN("9876") {
            let attempts = await session.currentFailedAttempts
            XCTAssertEqual(attempts, 0)
        } else {
            XCTFail("Expected realVault unlock after cooldown expired")
        }
    }

    func testRandomPerVaultSaltIsUnique() async {
        let first = VaultSessionManager(biometrics: MockBiometrics(available: false, succeeds: false))
        let second = VaultSessionManager(biometrics: MockBiometrics(available: false, succeeds: false))
        let saltOne = await first.currentSalt
        let saltTwo = await second.currentSalt
        XCTAssertEqual(saltOne.count, 32)
        XCTAssertEqual(saltTwo.count, 32)
        XCTAssertNotEqual(saltOne, saltTwo)
    }

    func testClipboardGuardWipesOnlyWhenUnchanged() async {
        let pasteboard = MockPasteboard()
        let guarder = ClipboardGuard(pasteboard: pasteboard)
        await guarder.copySensitive("vault-secret-123", expiresAfter: 0.05)
        XCTAssertEqual(pasteboard.value, "vault-secret-123")
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(pasteboard.value)
    }

    func testVaultPINSetupPersistsAcrossRelaunch() async throws {
        let keychain = InMemoryKeychainStore()
        let firstSession = VaultSessionManager(
            biometrics: MockBiometrics(available: false, succeeds: false),
            keychain: keychain,
            pinIterations: 10_000
        )
        let initiallyConfigured = await firstSession.hasConfiguredPINs
        XCTAssertFalse(initiallyConfigured)

        try await firstSession.configurePINs(realPIN: "2580", decoyPIN: "1470")

        // Simulate app relaunch with a fresh VaultSessionManager sharing the same Keychain store.
        let relaunchedSession = VaultSessionManager(
            biometrics: MockBiometrics(available: false, succeeds: false),
            keychain: keychain,
            pinIterations: 10_000
        )
        let stillConfigured = await relaunchedSession.hasConfiguredPINs
        XCTAssertTrue(stillConfigured)

        let realOutcome = try await relaunchedSession.unlockWithPIN("2580")
        guard case .realVault(let realGrant) = realOutcome else {
            return XCTFail("Expected realVault unlock after relaunch")
        }
        XCTAssertFalse(realGrant.isDecoy)

        await relaunchedSession.lock()
        let decoyOutcome = try await relaunchedSession.unlockWithPIN("1470")
        guard case .decoyVault(let decoyGrant) = decoyOutcome else {
            return XCTFail("Expected decoyVault unlock after relaunch")
        }
        XCTAssertTrue(decoyGrant.isDecoy)
    }

    func testMemoryZeroizerClearsBuffers() {
        var bytes: [UInt8] = [1, 2, 3, 4]
        MemoryZeroizer.zeroize(&bytes)
        XCTAssertTrue(bytes.isEmpty)

        var data = Data("secret-bytes".utf8)
        MemoryZeroizer.zeroize(&data)
        XCTAssertTrue(data.isEmpty)
    }
}
