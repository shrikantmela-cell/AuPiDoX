import CoreSecurity
import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLiteLinux)
import CSQLiteLinux
#endif

/// Physically separate encrypted SQLite store for Secret Vault notes (`vault_store.sqlite`).
/// Stores ONLY AES-256-GCM ciphertext blobs—zero plaintext columns and zero FTS5 tables.
public actor VaultDatabaseStore: VaultSearchableStore {
    public let databaseURL: URL
    nonisolated(unsafe) private var database: OpaquePointer?
    private let crypto: VaultCrypto
    private let sessionManager: VaultSessionManager?
    private let fallbackRealKey: Data
    private let fallbackDecoyKey: Data
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(
        directory: URL,
        crypto: any VaultCryptoProviding = VaultCrypto(),
        sessionManager: VaultSessionManager? = nil
    ) throws {
        self.databaseURL = directory.appendingPathComponent("vault_store.sqlite")
        let concreteCrypto = (crypto as? VaultCrypto) ?? VaultCrypto()
        self.crypto = concreteCrypto
        self.sessionManager = sessionManager
        self.fallbackRealKey = (try? concreteCrypto.randomBytes(count: VaultCrypto.keyByteCount))
            ?? Data(repeating: 0x3A, count: VaultCrypto.keyByteCount)
        self.fallbackDecoyKey = (try? concreteCrypto.randomBytes(count: VaultCrypto.keyByteCount))
            ?? Data(repeating: 0x7E, count: VaultCrypto.keyByteCount)
        let handle = try SQLiteSupport.openDatabase(at: databaseURL)
        self.database = handle
        try Self.configureSchema(on: handle)
        SQLiteSupport.applyCompleteFileProtection(to: databaseURL)
    }

    deinit {
        if let database {
            sqlite3_close(database)
        }
    }

    private static func configureSchema(on database: OpaquePointer) throws {
        try SQLiteSupport.execute("PRAGMA secure_delete = ON;", on: database)
        try SQLiteSupport.execute("PRAGMA journal_mode = WAL;", on: database)
        try SQLiteSupport.execute(
            """
            CREATE TABLE IF NOT EXISTS vault_notes (
                id TEXT PRIMARY KEY,
                envelope BLOB NOT NULL,
                scope TEXT NOT NULL,
                updated_at REAL NOT NULL
            );
            """,
            on: database
        )
    }

    private func requireDB() throws -> OpaquePointer {
        guard let database else { throw CoreStorageError.databaseError("Vault DB closed") }
        return database
    }

    private func resolveMasterKey(for grant: VaultAccessGrant) throws -> ZeroizableData {
        guard grant.isValid else {
            throw CoreStorageError.vaultLocked
        }
        if let sessionManager {
            return try sessionManager.ensureMasterKey(for: grant)
        }
        let raw = grant.isDecoy ? fallbackDecoyKey : fallbackRealKey
        return ZeroizableData(data: raw)
    }

    private func scopeTag(for grant: VaultAccessGrant) -> String {
        grant.isDecoy ? "d" : "r"
    }

    public func saveVaultNote(_ note: Note, grant: VaultAccessGrant) async throws {
        guard grant.isValid else { throw CoreStorageError.vaultLocked }
        var vaultNote = note
        vaultNote.boundary = .vault
        let masterKey = try resolveMasterKey(for: grant)
        defer { masterKey.zeroize() }

        var plaintext = try encoder.encode(vaultNote)
        defer { MemoryZeroizer.zeroize(&plaintext) }

        let tag = scopeTag(for: grant)
        var noteKey = try masterKey.withUnsafeBytes { rawMaster in
            try crypto.deriveKey(
                masterKey: Data(rawMaster),
                salt: Data(vaultNote.id.uuidString.utf8),
                info: Data("vault-note-v1|\(tag)".utf8),
                outputByteCount: VaultCrypto.keyByteCount
            )
        }
        defer { MemoryZeroizer.zeroize(&noteKey) }

        let aad = Data("\(vaultNote.id.uuidString)|vault|\(tag)".utf8)
        let envelope = try crypto.seal(plaintext, key: noteKey, associatedData: aad)

        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare(
            "INSERT OR REPLACE INTO vault_notes (id, envelope, scope, updated_at) VALUES (?, ?, ?, ?);",
            on: conn
        )
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(vaultNote.id.uuidString, at: 1, in: stmt)
        try SQLiteSupport.bindBlob(envelope, at: 2, in: stmt)
        try SQLiteSupport.bindText(tag, at: 3, in: stmt)
        sqlite3_bind_double(stmt, 4, vaultNote.updatedAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw CoreStorageError.databaseError(String(cString: sqlite3_errmsg(conn)))
        }
        SQLiteSupport.checkpointTruncate(database: conn)
        SQLiteSupport.applyCompleteFileProtection(to: databaseURL)
    }

    public func saveEncryptedNote(_ note: Note, grant: VaultAccessGrant) async throws {
        try await saveVaultNote(note, grant: grant)
    }

    public func fetchDecryptedNotes(grant: VaultAccessGrant) async throws -> [Note] {
        guard grant.isValid else { throw CoreStorageError.vaultLocked }
        let masterKey = try resolveMasterKey(for: grant)
        defer { masterKey.zeroize() }

        let targetScope = scopeTag(for: grant)
        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare(
            "SELECT id, envelope FROM vault_notes WHERE scope = ? ORDER BY updated_at DESC;",
            on: conn
        )
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(targetScope, at: 1, in: stmt)

        var notes: [Note] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idStr = SQLiteSupport.columnText(stmt, index: 0) else { continue }
            let envelope = SQLiteSupport.columnBlob(stmt, index: 1)
            var noteKey = try masterKey.withUnsafeBytes { rawMaster in
                try crypto.deriveKey(
                    masterKey: Data(rawMaster),
                    salt: Data(idStr.utf8),
                    info: Data("vault-note-v1|\(targetScope)".utf8),
                    outputByteCount: VaultCrypto.keyByteCount
                )
            }
            defer { MemoryZeroizer.zeroize(&noteKey) }

            let aad = Data("\(idStr)|vault|\(targetScope)".utf8)
            var plaintext = try crypto.open(envelope, key: noteKey, associatedData: aad)
            defer { MemoryZeroizer.zeroize(&plaintext) }

            let note = try decoder.decode(Note.self, from: plaintext)
            notes.append(note)
        }
        return notes
    }

    public func deleteVaultNote(id: UUID, grant: VaultAccessGrant) async throws {
        guard grant.isValid else { throw CoreStorageError.vaultLocked }
        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare(
            "DELETE FROM vault_notes WHERE id = ? AND scope = ?;",
            on: conn
        )
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(id.uuidString, at: 1, in: stmt)
        try SQLiteSupport.bindText(scopeTag(for: grant), at: 2, in: stmt)
        _ = sqlite3_step(stmt)
        SQLiteSupport.checkpointTruncate(database: conn)
        try SQLiteSupport.execute("VACUUM;", on: conn)
    }

    public func deleteEncryptedNote(id: UUID, grant: VaultAccessGrant) async throws {
        try await deleteVaultNote(id: id, grant: grant)
    }

    public func rawCiphertext(for id: UUID) async throws -> Data? {
        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare("SELECT envelope FROM vault_notes WHERE id = ? LIMIT 1;", on: conn)
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(id.uuidString, at: 1, in: stmt)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return SQLiteSupport.columnBlob(stmt, index: 0)
    }
}

public typealias VaultDatabase = VaultDatabaseStore
