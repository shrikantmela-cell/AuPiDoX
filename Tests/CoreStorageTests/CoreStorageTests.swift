import CoreSecurity
import CoreStorage
import Foundation
import XCTest

final class CoreStorageTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuPiDoXStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSession(realPIN: String = "246810", decoyPIN: String? = nil) throws -> VaultSessionManager {
        let keychain = StorageMockKeychain()
        let biometrics = StorageMockBiometrics()
        let pinManager = DuressPINManager(crypto: VaultCrypto(), keychain: keychain, iterations: 1_000)
        try pinManager.setRealPIN(realPIN)
        if let decoyPIN {
            try pinManager.setDuressPIN(decoyPIN)
        }
        return VaultSessionManager(
            crypto: VaultCrypto(),
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )
    }

    func testSQLitePersistenceAndNoteMoverAtomicPurge() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let session = try makeSession()
        guard case .realVault(let grant) = session.unlockWithPIN("246810") else {
            return XCTFail("Expected realVault unlock")
        }

        let secret = "AtomicSQLiteSecret_8831"
        let note = Note(title: "Tax Key", body: "Content \(secret)", tags: ["finance"])
        try await mainStore.saveNote(note)
        try await mainStore.recordVersionSnapshot(for: note, reason: "Pre-Move")

        let reopenedMain = try MainDatabaseStore(directory: dir)
        let fetched = try await reopenedMain.fetchNote(id: note.id)
        XCTAssertEqual(fetched?.body, note.body)

        let mover = NoteMover(mainStore: mainStore, vaultStore: vaultStore)
        try await mover.moveToVault(noteID: note.id, grant: grant)

        let afterMoveMain = try await mainStore.fetchNote(id: note.id)
        XCTAssertNil(afterMoveMain)
        let afterMoveFTS = try await mainStore.searchFTS(query: secret, limit: 10)
        XCTAssertTrue(afterMoveFTS.isEmpty)

        let rawMainSQLite = try Data(contentsOf: dir.appendingPathComponent("main_notes.sqlite"))
        XCTAssertNil(rawMainSQLite.range(of: Data(secret.utf8)))

        let vaultNotes = try await vaultStore.fetchDecryptedNotes(grant: grant)
        XCTAssertEqual(vaultNotes.count, 1)
        XCTAssertEqual(vaultNotes.first?.body, note.body)

        let rawVaultSQLite = try Data(contentsOf: dir.appendingPathComponent("vault_store.sqlite"))
        XCTAssertNil(rawVaultSQLite.range(of: Data(secret.utf8)))
    }

    func testTrashRecoverySelfDestructAndVersions() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try MainDatabaseStore(directory: dir)
        let oldDate = Date().addingTimeInterval(-35 * 86_400)
        let expiredTrash = Note(title: "Old", body: "OLD_TRASH_TOKEN", deletedAt: oldDate)
        try await store.saveNote(expiredTrash)

        let recentNote = Note(title: "Recent", body: "V1 body")
        try await store.saveNote(recentNote)
        try await store.recordVersionSnapshot(for: recentNote, reason: "Initial")
        var updated = recentNote
        updated.body = "V2 body"
        try await store.saveNote(updated)

        let versions = try await store.fetchVersionSnapshots(noteID: recentNote.id)
        XCTAssertEqual(versions.count, 1)
        XCTAssertEqual(versions.first?.body, "V1 body")

        let purgedCount = try await store.purgeExpiredTrash(olderThanDays: 30, now: Date())
        XCTAssertEqual(purgedCount, 1)
        let fetchedExpired = try await store.fetchNote(id: expiredTrash.id)
        XCTAssertNil(fetchedExpired)

        let otp = Note(title: "OTP", body: "SHRED_ME_NOW", expiresAt: Date().addingTimeInterval(-5))
        try await store.saveNote(otp)
        let shredded = try await store.purgeExpiredSelfDestructNotes(now: Date())
        XCTAssertEqual(shredded, 1)
        let fetchedOtp = try await store.fetchNote(id: otp.id)
        XCTAssertNil(fetchedOtp)
    }

    func testVaultBackupRoundTripAndMarkdownZipExcludesVault() async throws {
        let dir = try makeTempDir()
        let restoreDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: restoreDir)
        }

        let mainStore = try MainDatabaseStore(directory: dir)
        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let session = try makeSession()
        guard case .realVault(let grant) = session.unlockWithPIN("246810") else {
            return XCTFail("Unlock failed")
        }

        try await mainStore.saveNote(Note(title: "Public", body: "Public body"))
        try await vaultStore.saveVaultNote(Note(title: "Private", body: "SECRET_VAULT_ZIP_TOKEN"), grant: grant)

        let service = BackupExportService(mainStore: mainStore, vaultStore: vaultStore, iterations: 2_000)
        let backup = try await service.exportVaultBackup(passphrase: "GoldenSeal#2026", grant: grant)

        var tampered = backup
        tampered[tampered.count - 3] ^= 0xFF
        do {
            _ = try await service.importVaultBackup(tampered, passphrase: "GoldenSeal#2026", grant: grant)
            XCTFail("Expected tampered archive to throw")
        } catch {}

        let restoredMain = try MainDatabaseStore(directory: restoreDir)
        let restoredVault = try VaultDatabaseStore(directory: restoreDir, crypto: VaultCrypto())
        let restoreSvc = BackupExportService(mainStore: restoredMain, vaultStore: restoredVault, iterations: 2_000)
        let restored = try await restoreSvc.importVaultBackup(backup, passphrase: "GoldenSeal#2026", grant: grant)
        XCTAssertEqual(restored.count, 2)

        let zip = try await service.exportMarkdownZip(includeVaultNotes: false, grant: nil)
        XCTAssertEqual(Array(zip.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertNotNil(zip.range(of: Data("metadata.json".utf8)))
        XCTAssertNil(zip.range(of: Data("SECRET_VAULT_ZIP_TOKEN".utf8)))
    }
}

private final class StorageMockKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: Data] = [:]

    func saveRootKey(_ key: Data, account: String, requireBiometry: Bool) throws {
        lock.withLock { map[account] = key }
    }

    func loadRootKey(account: String, context: AnyObject?) throws -> Data? {
        lock.withLock { map[account] }
    }

    func deleteRootKey(account: String) throws {
        lock.withLock { _ = map.removeValue(forKey: account) }
    }
}

private final class StorageMockBiometrics: BiometricAuthenticating, @unchecked Sendable {
    var availableBiometryKind: BiometryKind { .faceID }
    func canEvaluateBiometrics() -> Bool { true }
    func evaluate(reason: String) async throws -> Bool { true }
}
