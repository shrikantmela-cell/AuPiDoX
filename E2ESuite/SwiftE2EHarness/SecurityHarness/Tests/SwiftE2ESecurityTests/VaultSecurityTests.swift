import XCTest
import Foundation
import CoreSecurity
import SwiftE2ESecuritySupport

final class VaultSecurityTests: XCTestCase {
    func testAES256GCMRoundTripAndTamperRejection() async throws {
        let crypto = VaultCrypto()
        let masterKey = Data((0..<32).map { UInt8($0) })
        let salt = Data("note-salt-16byte".utf8)
        let key = try crypto.deriveKey(masterKey: masterKey, salt: salt, info: Data("note-1:v1".utf8))
        let plaintext = Data("Top Secret Recovery Phrase 12 words".utf8)
        let aad = Data("note-1|v1".utf8)

        let sealed = try crypto.seal(plaintext, key: key, associatedData: aad)
        let opened = try crypto.open(sealed, key: key, associatedData: aad)
        XCTAssertEqual(opened, plaintext)
        XCTAssertGreaterThanOrEqual(sealed.count, VaultCrypto.minimumEnvelopeByteCount + plaintext.count)

        // 1-bit tamper in version [0], salt [1..<33], nonce [33..<45], every ciphertext byte, and tag must fail
        var bitFlipIndices = [0, 1, 32, 33, 44, sealed.count - 16, sealed.count - 1]
        let ctStart = 45
        let ctEnd = sealed.count - 16
        if ctStart < ctEnd {
            bitFlipIndices.append(contentsOf: ctStart..<ctEnd)
        }
        for idx in Set(bitFlipIndices).sorted() {
            var tampered = sealed
            tampered[idx] ^= 0x01
            XCTAssertThrowsError(
                try crypto.open(tampered, key: key, associatedData: aad),
                "1-bit tamper at envelope index \(idx) must fail authentication"
            )
        }

        // Wrong AAD, missing AAD, wrong 1-bit-flipped key, and truncations must fail
        XCTAssertThrowsError(try crypto.open(sealed, key: key, associatedData: Data("note-2|v1".utf8)))
        XCTAssertThrowsError(try crypto.open(sealed, key: key, associatedData: nil))

        var wrongKey = key
        wrongKey[0] ^= 0x01
        XCTAssertThrowsError(try crypto.open(sealed, key: wrongKey, associatedData: aad))

        for truncatedLen in [0, VaultCrypto.minimumEnvelopeByteCount - 1, sealed.count - 1] {
            XCTAssertThrowsError(try crypto.open(Data(sealed.prefix(truncatedLen)), key: key, associatedData: aad))
        }

        // Raw AES-256-GCM (nonce + ciphertext + tag) round-trip and 1-bit tamper across nonce/ct/tag/AAD
        let rawNonce = try crypto.randomBytes(count: VaultCrypto.nonceByteCount)
        let rawCombined = try crypto.sealGCMRaw(plaintext: plaintext, key: key, nonce: rawNonce, associatedData: aad)
        XCTAssertEqual(try crypto.openGCMRaw(combined: rawCombined, key: key, associatedData: aad), plaintext)

        for idx in [0, 11, 12, rawCombined.count - 17, rawCombined.count - 16, rawCombined.count - 1] {
            var badRaw = rawCombined
            badRaw[idx] ^= 0x01
            XCTAssertThrowsError(
                try crypto.openGCMRaw(combined: badRaw, key: key, associatedData: aad),
                "1-bit tamper in raw GCM at index \(idx) must fail"
            )
        }
        XCTAssertThrowsError(try crypto.openGCMRaw(combined: rawCombined, key: key, associatedData: Data("wrong".utf8)))
        XCTAssertThrowsError(try crypto.openGCMRaw(combined: Data(rawCombined.prefix(27)), key: key, associatedData: aad))
    }

    func testHKDFPerNoteKeyIsolation() async throws {
        let crypto = VaultCrypto()
        let masterKey = Data((0..<32).map { UInt8($0 ^ 0xAA) })
        let keyA = try crypto.deriveKey(masterKey: masterKey, salt: Data("saltA".utf8), info: Data("noteA".utf8))
        let keyB = try crypto.deriveKey(masterKey: masterKey, salt: Data("saltB".utf8), info: Data("noteB".utf8))
        XCTAssertEqual(keyA.count, 32)
        XCTAssertEqual(keyB.count, 32)
        XCTAssertNotEqual(keyA, keyB)

        let sealedA = try crypto.seal(Data("Vault Note A".utf8), key: keyA, associatedData: Data("noteA".utf8))
        XCTAssertThrowsError(try crypto.open(sealedA, key: keyB, associatedData: Data("noteA".utf8)))

        let keychain = OpaqueMockKeychainStore()
        try keychain.saveRootKey(masterKey, account: "vault.master", requireBiometry: true)
        XCTAssertEqual(keychain.lastBiometryRequirement, true)
        XCTAssertEqual(try keychain.loadRootKey(account: "vault.master", context: nil), masterKey)
        try keychain.deleteRootKey(account: "vault.master")
        XCTAssertNil(try keychain.loadRootKey(account: "vault.master", context: nil))
    }

    func testVaultSessionPINBiometricAndDuressDecoy() async throws {
        let (manager, keychain, bio, pinManager) = try OpaqueSecurityFactory.makeSession(
            realPIN: "246810",
            duressPIN: "999999",
            biometricsAvailable: true,
            biometricsSucceed: true
        )

        // Real PIN -> .realVault + 32-byte real master key (biometry-protected in keychain)
        let realOutcome = manager.unlockWithPIN("246810")
        guard case .realVault(let realGrant) = realOutcome else {
            return XCTFail("Expected .realVault for valid PIN")
        }
        XCTAssertTrue(realGrant.isValid)
        let realKey = try manager.ensureMasterKey(for: realGrant).copyData()
        XCTAssertEqual(realKey.count, 32)
        XCTAssertEqual(keychain.biometryRequirement(for: VaultSessionManager.rootKeyAccount), true)

        manager.lock()
        XCTAssertFalse(realGrant.isValid)
        XCTAssertThrowsError(try manager.ensureMasterKey(for: realGrant))

        // Duress PIN -> .decoyVault + distinct 32-byte decoy master key (never requires biometry)
        let decoyOutcome = manager.unlockWithPIN("999999")
        guard case .decoyVault(let decoyGrant) = decoyOutcome else {
            return XCTFail("Expected .decoyVault for Duress PIN")
        }
        XCTAssertTrue(decoyGrant.isValid)
        let decoyKey = try manager.ensureMasterKey(for: decoyGrant).copyData()
        XCTAssertEqual(decoyKey.count, 32)
        XCTAssertNotEqual(realKey, decoyKey)
        XCTAssertEqual(keychain.biometryRequirement(for: DuressPINManager.decoyAccount), false)
        XCTAssertEqual(keychain.biometryRequirement(for: VaultSessionManager.decoyKeyAccount), false)

        manager.lock()
        XCTAssertFalse(decoyGrant.isValid)
        XCTAssertThrowsError(try manager.ensureMasterKey(for: decoyGrant))

        // Wrong PIN -> .denied
        guard case .denied = manager.unlockWithPIN("000000") else {
            return XCTFail("Expected .denied for invalid PIN")
        }
        XCTAssertFalse(manager.isUnlocked)

        // Biometric unlock -> .realVault
        let bioOutcome = await manager.unlockWithBiometrics()
        guard case .realVault(let bioGrant) = bioOutcome else {
            return XCTFail("Expected .realVault for biometric unlock")
        }
        XCTAssertTrue(bioGrant.isValid)

        // Biometric denial fallback -> .denied
        bio.setBehavior(available: false, shouldSucceed: false)
        manager.lock()
        let deniedBio = await manager.unlockWithBiometrics()
        guard case .denied = deniedBio else {
            return XCTFail("Expected .denied when biometrics unavailable")
        }
        XCTAssertTrue(pinManager.hasRealPIN)
    }

    func testDuressPINAntiTipoffAndValidation() throws {
        // Without duress PIN configured, invalid PINs return .denied
        let (manager, _, _, pinManager) = try OpaqueSecurityFactory.makeSession(
            realPIN: "246810",
            duressPIN: nil
        )
        XCTAssertFalse(pinManager.hasDuressPIN)
        guard case .denied = manager.unlockWithPIN("999999"),
              case .denied = manager.unlockWithPIN("000000"),
              case .denied = manager.unlockWithPIN("") else {
            return XCTFail("Wrong/empty PIN must return .denied when Duress PIN is absent")
        }

        // Same duress PIN as real PIN must be rejected
        XCTAssertThrowsError(try pinManager.setDuressPIN("246810")) { error in
            XCTAssertEqual(error as? DuressPINError, .duressMatchesRealPIN)
        }
        XCTAssertThrowsError(try pinManager.setDuressPIN("12")) { error in
            XCTAssertEqual(error as? DuressPINError, .pinTooShort(minimum: DuressPINManager.minimumPINLength))
        }

        // After configuring duress PIN, wrong PINs still return identical .denied outcome
        try pinManager.setDuressPIN("999999")
        XCTAssertTrue(pinManager.hasDuressPIN)
        guard case .denied = manager.unlockWithPIN("000000"),
              case .denied = manager.unlockWithPIN("") else {
            return XCTFail("Wrong/empty PIN must return identical .denied with Duress PIN configured")
        }

        // Real & decoy remain distinct valid grants
        guard case .realVault(let rg) = manager.unlockWithPIN("246810") else {
            return XCTFail("Expected .realVault")
        }
        XCTAssertTrue(rg.isValid)
        manager.lock()
        guard case .decoyVault(let dg) = manager.unlockWithPIN("999999") else {
            return XCTFail("Expected .decoyVault")
        }
        XCTAssertTrue(dg.isValid)
        manager.lock()
    }

    func testVaultAutoLockAndMemoryZeroizer() async throws {
        var bytes: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF, 0x42, 0x99]
        MemoryZeroizer.zeroize(&bytes)
        XCTAssertEqual(bytes.count, 6)
        XCTAssertTrue(bytes.allSatisfy { $0 == 0 })

        var sensitiveData = Data([1, 2, 3, 4, 5, 6, 7, 8])
        MemoryZeroizer.zeroize(&sensitiveData)
        XCTAssertTrue(sensitiveData.isEmpty)

        let zeroizable = ZeroizableData(bytes: [0xCA, 0xFE, 0xBA, 0xBE])
        XCTAssertEqual(try zeroizable.copyData(), Data([0xCA, 0xFE, 0xBA, 0xBE]))
        zeroizable.zeroize()
        XCTAssertTrue(zeroizable.isZeroized)
        XCTAssertThrowsError(try zeroizable.copyData()) { error in
            XCTAssertEqual(error as? ZeroizableDataError, .alreadyZeroized)
        }

        let clock = OpaqueTestClock()
        let (manager, _, _, _) = try OpaqueSecurityFactory.makeSession(
            realPIN: "135790",
            interval: .immediate,
            clock: clock
        )
        guard case .realVault(let grant) = manager.unlockWithPIN("135790") else {
            return XCTFail("Expected .realVault unlock")
        }
        XCTAssertTrue(manager.isUnlocked)
        XCTAssertTrue(grant.isValid)
        XCTAssertFalse(manager.checkAutoLockIfNeeded())

        // Background entry under .immediate must immediately lock & invalidate grant
        manager.handleAppDidEnterBackground()
        XCTAssertFalse(manager.isUnlocked)
        XCTAssertFalse(grant.isValid)
        XCTAssertNil(manager.activeGrant)
        XCTAssertThrowsError(try manager.ensureMasterKey(for: grant))
    }

    func testTimedAutoLockExpiration() throws {
        let clock = OpaqueTestClock()
        let (manager, _, _, _) = try OpaqueSecurityFactory.makeSession(
            realPIN: "135790",
            interval: .thirtySeconds,
            clock: clock
        )

        for interval in [AutoLockInterval.thirtySeconds, .oneMinute, .fiveMinutes] {
            manager.setAutoLockInterval(interval)
            guard case .realVault(let grant) = manager.unlockWithPIN("135790") else {
                return XCTFail("Expected .realVault unlock")
            }

            clock.advance(by: interval.rawValue - 1)
            XCTAssertFalse(manager.checkAutoLockIfNeeded())
            XCTAssertTrue(grant.isValid)

            // User activity resets the countdown
            manager.recordUserActivity()
            clock.advance(by: interval.rawValue - 1)
            XCTAssertFalse(manager.checkAutoLockIfNeeded())
            XCTAssertTrue(grant.isValid)

            // Reaching interval triggers lock & invalidates grant
            clock.advance(by: 1)
            XCTAssertTrue(manager.checkAutoLockIfNeeded())
            XCTAssertFalse(manager.isUnlocked)
            XCTAssertFalse(grant.isValid)
            XCTAssertNil(manager.activeGrant)
            XCTAssertThrowsError(try manager.ensureMasterKey(for: grant))
        }
    }

    func testClipboardGuardChangeCountAndExpiration() async throws {
        let clock = OpaqueTestClock()
        let pasteboard = OpaqueMockPasteboard()
        let guarder = ClipboardGuard(pasteboard: pasteboard, now: clock.now)

        // 1. Copy sensitive token with 30s expiration and unchanged changeCount -> cleared on expiry
        guarder.copySensitive("SecretVaultToken_30s", expiresAfter: 30)
        XCTAssertEqual(pasteboard.string, "SecretVaultToken_30s")
        XCTAssertEqual(pasteboard.lastExpirationDate, clock.now().addingTimeInterval(30))

        clock.advance(by: 29)
        XCTAssertFalse(guarder.clearIfExpired())
        XCTAssertEqual(pasteboard.string, "SecretVaultToken_30s")

        clock.advance(by: 1)
        XCTAssertTrue(guarder.clearIfExpired())
        XCTAssertNil(pasteboard.string)

        // 2. Async scheduled Task timer clears pasteboard automatically
        let asyncPasteboard = OpaqueMockPasteboard()
        let asyncGuard = ClipboardGuard(pasteboard: asyncPasteboard)
        asyncGuard.copySensitive("AsyncSecret_50ms", expiresAfter: 0.05)
        XCTAssertEqual(asyncPasteboard.string, "AsyncSecret_50ms")
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertNil(asyncPasteboard.string)

        // 3. If user copies something else (changeCount increments), expiration preserves new content
        guarder.copySensitive("SecretVaultToken_2", expiresAfter: 30)
        pasteboard.string = "PublicURL"
        clock.advance(by: 35)
        XCTAssertFalse(guarder.clearIfExpired())
        XCTAssertEqual(pasteboard.string, "PublicURL")

        // 4. Superseding copy resets the expiration timer
        guarder.copySensitive("SecretOld", expiresAfter: 30)
        clock.advance(by: 20)
        guarder.copySensitive("SecretNew", expiresAfter: 30)
        clock.advance(by: 15)
        XCTAssertFalse(guarder.clearIfExpired())
        XCTAssertEqual(pasteboard.string, "SecretNew")
        clock.advance(by: 15)
        XCTAssertTrue(guarder.clearIfExpired())
        XCTAssertNil(pasteboard.string)

        // 5. Explicit immediate clear when unchanged
        guarder.copySensitive("LockClearSecret", expiresAfter: 30)
        XCTAssertTrue(guarder.clearNowIfUnchanged())
        XCTAssertNil(pasteboard.string)
    }

    func testClipboardGuardEmptyCopyIsNoOp() {
        let clock = OpaqueTestClock()
        let pasteboard = OpaqueMockPasteboard()
        pasteboard.string = "KeepMe"
        let countBefore = pasteboard.changeCount

        let guarder = ClipboardGuard(pasteboard: pasteboard, now: clock.now)
        guarder.copySensitive("", expiresAfter: 30)

        XCTAssertEqual(pasteboard.string, "KeepMe", "Empty copySensitive must be a no-op and preserve existing pasteboard")
        XCTAssertEqual(pasteboard.changeCount, countBefore, "Empty copySensitive must not increment pasteboard changeCount")
        clock.advance(by: 35)
        XCTAssertFalse(guarder.clearIfExpired())
        XCTAssertEqual(pasteboard.string, "KeepMe")
    }
}
