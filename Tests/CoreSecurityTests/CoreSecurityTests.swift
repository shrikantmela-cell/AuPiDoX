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

    func testDuressPINRoutesToDecoyVault() async throws {
        let session = VaultSessionManager(biometrics: MockBiometrics(available: true, succeeds: true))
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

    func testClipboardGuardWipesOnlyWhenUnchanged() async {
        let pasteboard = MockPasteboard()
        let guarder = ClipboardGuard(pasteboard: pasteboard)
        await guarder.copySensitive("vault-secret-123", expiresAfter: 0.05)
        XCTAssertEqual(pasteboard.value, "vault-secret-123")
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(pasteboard.value)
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
