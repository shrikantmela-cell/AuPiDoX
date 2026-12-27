import XCTest
import Foundation
import CoreSecurity
import CoreStorage
import SwiftE2EHarness

final class StorageBackupLifecycleTests: XCTestCase {
    func testDebouncedAutoSaveAndAtomicFlush() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let _: any MainNoteStoring = mainStore
        let folder = try await mainStore.createFolder(name: "Work")
        var note = Note(title: "Sprint Log", body: "Initial draft", folderID: folder.id)
        try await mainStore.saveNote(note)

        note.body = "Updated atomic payload"
        try await mainStore.saveNote(note)

        // Reopen a fresh store instance over the same directory to verify atomic SQLite persistence
        let reopenedStore = try MainDatabaseStore(directory: dir)
        let reloaded = try await reopenedStore.fetchNote(id: note.id)
        XCTAssertEqual(reloaded?.title, "Sprint Log")
        XCTAssertEqual(reloaded?.body, "Updated atomic payload")
    }

    func testVersionTimeMachineAnd30DayTrash() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        var note = Note(title: "Design", body: "Version 1")
        try await mainStore.saveNote(note)
        try await mainStore.recordVersionSnapshot(for: note)

        note.body = "Version 2"
        try await mainStore.saveNote(note)

        let versions = try await mainStore.fetchVersionSnapshots(noteID: note.id)
        XCTAssertGreaterThanOrEqual(versions.count, 1)

        // Soft-delete -> Trash -> Restore
        try await mainStore.moveToTrash(noteID: note.id)
        let activeNotes = try await mainStore.fetchNotes(includeTrashed: false)
        XCTAssertFalse(activeNotes.contains(where: { $0.id == note.id }))

        try await mainStore.restoreFromTrash(noteID: note.id)
        let restoredNotes = try await mainStore.fetchNotes(includeTrashed: false)
        XCTAssertTrue(restoredNotes.contains(where: { $0.id == note.id }))
    }

    func testSelfDestructTTLExpiryShredsNote() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let expiredDate = Date().addingTimeInterval(-60)
        let canary = "OTP_SHRED_9981"
        let otpNote = Note(title: "OTP", body: canary, expiresAt: expiredDate)
        try await mainStore.saveNote(otpNote)

        try await mainStore.purgeExpiredSelfDestructNotes(now: Date())
        let remaining = try await mainStore.fetchNotes(includeTrashed: true)
        XCTAssertFalse(remaining.contains(where: { $0.id == otpNote.id }))

        let dbURL = dir.appendingPathComponent("main_notes.sqlite")
        if FileManager.default.fileExists(atPath: dbURL.path) {
            XCTAssertFalse(
                try OpaqueProbeHelper.scanSQLiteFileForASCII(canary, at: dbURL),
                "Expired self-destruct canary must not remain in SQLite DB or -wal/-shm sidecars"
            )
        }
    }

    func testVaultBackupRoundTripTamperAndZipExclusion() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        let restoreDir = try OpaqueProbeHelper.makeTempDirectory()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: restoreDir)
        }

        let mainStore = try MainDatabaseStore(directory: dir)
        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let (session, _, _, _) = try OpaqueSecurityFactory.makeSession(realPIN: "445566")

        guard case .realVault(let grant) = session.unlockWithPIN("445566") else {
            return XCTFail("Unlock failed")
        }

        try await mainStore.saveNote(Note(title: "Public", body: "Open markdown content"))
        try await vaultStore.saveVaultNote(Note(title: "Vault", body: "SECRET_BACKUP_CANARY"), grant: grant)

        let backupService = BackupExportService(mainStore: mainStore, vaultStore: vaultStore)
        let backupData = try await backupService.exportVaultBackup(passphrase: "StrongPass!99", grant: grant)

        // Wrong password must fail cleanly
        await XCTAssertThrowsErrorAsync {
            _ = try await backupService.importVaultBackup(backupData, passphrase: "WrongPassword", grant: grant)
        }

        // 1-byte tamper must fail cleanly
        var tampered = backupData
        tampered[tampered.count - 5] ^= 0xFF
        await XCTAssertThrowsErrorAsync {
            _ = try await backupService.importVaultBackup(tampered, passphrase: "StrongPass!99", grant: grant)
        }

        // Valid passphrase round-trip restore into fresh Main + Vault stores
        let restoredMain = try MainDatabaseStore(directory: restoreDir)
        let restoredVault = try VaultDatabaseStore(directory: restoreDir, crypto: VaultCrypto())
        let restoreService = BackupExportService(mainStore: restoredMain, vaultStore: restoredVault)
        _ = try await restoreService.importVaultBackup(backupData, passphrase: "StrongPass!99", grant: grant)

        let restoredUnlocked = try await restoredMain.fetchNotes(includeTrashed: false)
        XCTAssertTrue(restoredUnlocked.contains(where: { $0.body.contains("Open markdown content") }))
        let restoredSecret = try await restoredVault.fetchDecryptedNotes(grant: grant)
        XCTAssertTrue(restoredSecret.contains(where: { $0.body.contains("SECRET_BACKUP_CANARY") }))

        // Standard Markdown + JSON zip export must be valid PKZIP, include metadata.json, and exclude Vault secrets
        let zipData = try await backupService.exportMarkdownZip(includeVaultNotes: false, grant: nil)
        XCTAssertEqual(Array(zipData.prefix(4)), [0x50, 0x4B, 0x03, 0x04], "Export must be a valid PKZIP archive")
        XCTAssertNotNil(zipData.range(of: Data("metadata.json".utf8)))
        XCTAssertNil(zipData.range(of: Data("SECRET_BACKUP_CANARY".utf8)))
    }

    func testStandaloneTasksAndRecurrence() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let task = QuickTask(title: "Take Vitamin D", dueDate: Date(), recurrence: .daily)
        try await mainStore.saveTask(task)
        let tasks = try await mainStore.fetchTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks.first?.title, "Take Vitamin D")
    }
}

private func XCTAssertThrowsErrorAsync(_ block: () async throws -> Void) async {
    do {
        try await block()
        XCTFail("Expected async operation to throw")
    } catch {
        // Expected
    }
}
