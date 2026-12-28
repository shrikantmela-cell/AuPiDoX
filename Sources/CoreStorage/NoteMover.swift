import CoreSecurity
import Foundation

/// Atomically moves a note between `MainDatabaseStore` and `VaultDatabaseStore`.
/// Moving to Vault encrypts into `vault_store.sqlite`, verifies round-trip decryption,
/// and permanently purges the plaintext note, FTS5 tokens, snapshots, and vectors from `main_notes.sqlite`.
public final class NoteMover: Sendable {
    private let mainStore: MainDatabaseStore
    private let vaultStore: VaultDatabaseStore

    public init(mainStore: MainDatabaseStore, vaultStore: VaultDatabaseStore) {
        self.mainStore = mainStore
        self.vaultStore = vaultStore
    }

    public func moveToVault(noteID: UUID, grant: VaultAccessGrant) async throws {
        guard grant.isValid else { throw CoreStorageError.vaultLocked }
        guard let existing = try await mainStore.fetchNote(id: noteID) else {
            throw CoreStorageError.noteNotFound(noteID)
        }
        var vaultNote = existing
        vaultNote.boundary = .vault
        try await vaultStore.saveVaultNote(vaultNote, grant: grant)
        let verified = try await vaultStore.fetchDecryptedNotes(grant: grant).contains { $0.id == noteID }
        guard verified else {
            throw CoreStorageError.backupVerificationFailed
        }
        try await mainStore.permanentlyDeleteNote(id: noteID)
    }

    public func moveToMain(noteID: UUID, grant: VaultAccessGrant) async throws {
        guard grant.isValid else { throw CoreStorageError.vaultLocked }
        let vaultNotes = try await vaultStore.fetchDecryptedNotes(grant: grant)
        guard var existing = vaultNotes.first(where: { $0.id == noteID }) else {
            throw CoreStorageError.noteNotFound(noteID)
        }
        existing.boundary = .main
        existing.updatedAt = Date()
        try await mainStore.saveNote(existing)
        guard try await mainStore.fetchNote(id: noteID) != nil else {
            throw CoreStorageError.backupVerificationFailed
        }
        try await vaultStore.deleteVaultNote(id: noteID, grant: grant)
    }
}
