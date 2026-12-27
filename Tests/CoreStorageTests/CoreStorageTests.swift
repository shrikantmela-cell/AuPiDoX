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

    func testMainAndVaultDatabasesPersistToDiskWithoutPlaintextVaultLeak() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aupidox-persist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let mainURL = tempDir.appendingPathComponent("main.json")
        let vaultURL = tempDir.appendingPathComponent("vault.json")
        let widgetURL = tempDir.appendingPathComponent("widget_snapshot.json")

        let crypto = PlatformVaultCrypto()
        let rootKey = try crypto.randomBytes(count: 32)
        let session = VaultSessionManager(biometrics: AlwaysTrueBiometrics())
        let grant = try await session.unlockWithBiometrics()

        let mainWriter = MainDatabase(storageURL: mainURL)
        let vaultWriter = VaultDatabase(crypto: crypto, sessionManager: session, rootKey: rootKey, storageURL: vaultURL)
        let publicNote = Note(title: "Travel Plan", body: "Kyoto autumn", tags: ["personal"], boundary: .main)
        let secretNote = Note(title: "Seed Phrase", body: "aurora-golden-cipher-8821", boundary: .vault)
        try await mainWriter.saveNote(publicNote)
        try await mainWriter.saveTask(QuickTask(title: "Pack charger"))
        try await vaultWriter.saveEncryptedNote(secretNote, grant: grant)

        let rawVaultBytes = try Data(contentsOf: vaultURL)
        XCTAssertNil(rawVaultBytes.range(of: Data("Seed Phrase".utf8)))
        XCTAssertNil(rawVaultBytes.range(of: Data("aurora-golden-cipher-8821".utf8)))

        // Re-instantiate both databases from disk to verify persistence across relaunch.
        let mainReader = MainDatabase(storageURL: mainURL)
        let loadedNotes = try await mainReader.fetchAllNotes(includeDeleted: false)
        let loadedTasks = try await mainReader.fetchTasks()
        XCTAssertEqual(loadedNotes.first?.title, "Travel Plan")
        XCTAssertEqual(loadedTasks.first?.title, "Pack charger")

        let vaultReader = VaultDatabase(crypto: crypto, sessionManager: session, rootKey: rootKey, storageURL: vaultURL)
        let decrypted = try await vaultReader.fetchDecryptedNotes(grant: grant)
        XCTAssertEqual(decrypted.first?.title, "Seed Phrase")
        XCTAssertEqual(decrypted.first?.body, "aurora-golden-cipher-8821")

        // Verify widget snapshot writer strictly omits .vault notes.
        let widgetStore = WidgetSnapshotStore()
        try await widgetStore.writeSnapshot(from: [publicNote, secretNote], tasks: loadedTasks, to: widgetURL)
        let snapshotData = try Data(contentsOf: widgetURL)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: snapshotData)
        XCTAssertEqual(decoded.recentTitles, ["Travel Plan"])
        XCTAssertEqual(decoded.openTaskCount, 1)
    }

    func testCorruptDatabaseIsNotSilentlyOverwritten() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aupidox-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let mainURL = tempDir.appendingPathComponent("main.json")
        let sentinelBytes = Data("not-valid-json".utf8)
        try sentinelBytes.write(to: mainURL)

        let database = MainDatabase(storageURL: mainURL)
        let loadErr = await database.persistenceLoadError
        XCTAssertNotNil(loadErr)

        do {
            _ = try await database.fetchAllNotes(includeDeleted: false)
            XCTFail("Expected fetchAllNotes to throw on corrupt database")
        } catch {
            // Expected fail-closed behavior.
        }

        do {
            try await database.saveNote(Note(title: "New", body: "Should not overwrite"))
            XCTFail("Expected saveNote to throw on corrupt database")
        } catch {
            // Expected fail-closed behavior.
        }

        let afterBytes = try Data(contentsOf: mainURL)
        XCTAssertEqual(afterBytes, sentinelBytes)
    }
}
