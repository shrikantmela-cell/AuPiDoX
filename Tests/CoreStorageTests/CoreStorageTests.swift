import CoreSecurity
import CoreStorage
import Foundation
import XCTest

private struct AlwaysTrueBiometrics: BiometricAuthenticating {
    func canEvaluateBiometrics() -> Bool { true }
    func evaluate(reason: String) async throws -> Bool { true }
}

final class CoreStorageTests: XCTestCase {
    func testNoteMoverAtomicallyEncryptsAndPurgesMainDB() async throws {
        let crypto = PlatformVaultCrypto()
        let rootKey = try crypto.randomBytes(count: 32)
        let session = VaultSessionManager(biometrics: AlwaysTrueBiometrics())
        let grant = try await session.unlockWithBiometrics()

        let mainDB = MainDatabase()
        let vaultDB = VaultDatabase(crypto: crypto, sessionManager: session, rootKey: rootKey)
        let mover = NoteMover(mainDB: mainDB, vaultDB: vaultDB)

        let note = Note(title: "Passport Backup", body: "secret-passport-991", boundary: .main)
        try await mainDB.saveNote(note)
        try await mover.moveToVault(noteID: note.id, grant: grant)

        let inMain = try await mainDB.fetchNote(id: note.id)
        XCTAssertNil(inMain)

        let inVault = try await vaultDB.fetchDecryptedNotes(grant: grant)
        XCTAssertEqual(inVault.count, 1)
        XCTAssertEqual(inVault.first?.boundary, .vault)
    }

    func testTrashPurgeAndSelfDestruct() async throws {
        let mainDB = MainDatabase()
        let now = Date()
        let oldDeleted = Note(title: "Old Trash", body: "gone", deletedAt: now.addingTimeInterval(-31 * 86_400))
        let selfDestruct = Note(title: "OTP", body: "123456", expiresAt: now.addingTimeInterval(-60))
        try await mainDB.saveNote(oldDeleted)
        try await mainDB.saveNote(selfDestruct)

        let trashCount = try await mainDB.purgeExpiredTrash(olderThanDays: 30, now: now)
        let destructCount = try await mainDB.purgeExpiredSelfDestruct(now: now)
        XCTAssertEqual(trashCount, 1)
        XCTAssertEqual(destructCount, 1)
    }

    func testEncryptedBackupRoundTripAndWidgetSnapshotIsolation() async throws {
        let archive = EncryptedBackupArchive(iterations: 10_000)
        let mainNote = Note(title: "Public", body: "Groceries", boundary: .main)
        let vaultNote = Note(title: "Vault Secret", body: "Keys", boundary: .vault)

        let data = try archive.export(notes: [mainNote, vaultNote], password: "backup-password")
        let dataTwo = try archive.export(notes: [mainNote, vaultNote], password: "backup-password")
        XCTAssertNotEqual(data, dataTwo)
        XCTAssertEqual(data.prefix(8), EncryptedBackupArchive.magic)

        let restored = try archive.import(archive: data, password: "backup-password")
        XCTAssertEqual(restored.count, 2)
        XCTAssertThrowsError(try archive.import(archive: data, password: "wrong-password"))

        var tamperedHeader = data
        tamperedHeader[14] ^= 0xFF
        XCTAssertThrowsError(try archive.import(archive: tamperedHeader, password: "backup-password"))

        let snapshotStore = WidgetSnapshotStore()
        let snapshot = await snapshotStore.buildSnapshot(from: [mainNote, vaultNote], tasks: [QuickTask(title: "Pay bill")])
        XCTAssertEqual(snapshot.recentTitles, ["Public"])
        XCTAssertEqual(snapshot.openTaskCount, 1)
    }
}
