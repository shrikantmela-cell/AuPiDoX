import CoreSecurity
import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLiteLinux)
import CSQLiteLinux
#endif

/// Physically isolated SQLite3 + FTS5 store for UNLOCKED (`.main`) notes, folders, tasks, and versions.
/// Strictly rejects `.vault` notes and enforces `PRAGMA secure_delete = ON` + `FileProtectionType.complete`.
public actor MainDatabaseStore: MainNoteStoring, MainSearchableStore {
    public let databaseURL: URL
    nonisolated(unsafe) internal var database: OpaquePointer?
    internal let encoder = JSONEncoder()
    internal let decoder = JSONDecoder()

    public init(directory: URL) throws {
        self.databaseURL = directory.appendingPathComponent("main_notes.sqlite")
        let handle = try SQLiteSupport.openDatabase(at: databaseURL)
        self.database = handle
        try Self.configureSchema(on: handle)
        SQLiteSupport.applyCompleteFileProtection(to: databaseURL)
    }

    public init(storageURL: URL) throws {
        self.databaseURL = storageURL
        let handle = try SQLiteSupport.openDatabase(at: storageURL)
        self.database = handle
        try Self.configureSchema(on: handle)
        SQLiteSupport.applyCompleteFileProtection(to: storageURL)
    }

    deinit {
        if let database {
            sqlite3_close(database)
        }
    }

    private static func configureSchema(on database: OpaquePointer) throws {
        try SQLiteSupport.execute("PRAGMA secure_delete = ON;", on: database)
        try SQLiteSupport.execute("PRAGMA journal_mode = WAL;", on: database)
        try configureNotesSchema(on: database)
        try configureSupportingSchema(on: database)
    }

    private static func configureNotesSchema(on database: OpaquePointer) throws {
        try SQLiteSupport.execute(
            """
            CREATE TABLE IF NOT EXISTS notes (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                body TEXT NOT NULL,
                folder_id TEXT,
                tags_json TEXT NOT NULL,
                is_pinned INTEGER NOT NULL,
                is_archived INTEGER NOT NULL DEFAULT 0,
                paper_tint TEXT NOT NULL,
                boundary TEXT NOT NULL,
                expires_at REAL,
                reminder_date REAL,
                ocr_text TEXT,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                deleted_at REAL
            );
            """,
            on: database
        )
        try SQLiteSupport.execute(
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts
            USING fts5(note_id UNINDEXED, title, body, tags, ocr_text);
            """,
            on: database
        )
    }

    private static func configureSupportingSchema(on database: OpaquePointer) throws {
        try SQLiteSupport.execute(
            """
            CREATE TABLE IF NOT EXISTS folders (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                icon_name TEXT NOT NULL,
                sort_order INTEGER NOT NULL
            );
            """,
            on: database
        )
        try SQLiteSupport.execute(
            """
            CREATE TABLE IF NOT EXISTS tasks (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                is_completed INTEGER NOT NULL,
                due_date REAL,
                recurrence TEXT NOT NULL,
                created_at REAL NOT NULL
            );
            """,
            on: database
        )
        try SQLiteSupport.execute(
            """
            CREATE TABLE IF NOT EXISTS versions (
                id TEXT PRIMARY KEY,
                note_id TEXT NOT NULL,
                title TEXT NOT NULL,
                body TEXT NOT NULL,
                reason TEXT NOT NULL,
                created_at REAL NOT NULL
            );
            """,
            on: database
        )
        try SQLiteSupport.execute(
            """
            CREATE TABLE IF NOT EXISTS semantic_vectors (
                note_id TEXT PRIMARY KEY,
                vector_json TEXT NOT NULL
            );
            """,
            on: database
        )
    }

    internal func requireDB() throws -> OpaquePointer {
        guard let database else { throw CoreStorageError.databaseError("Database closed") }
        return database
    }

    public func saveNote(_ note: Note) async throws {
        guard note.boundary == .main else {
            throw CoreStorageError.invalidBoundary(expected: .main, actual: note.boundary)
        }
        let conn = try requireDB()
        let tagsData = try encoder.encode(note.tags)
        let tagsJSON = String(data: tagsData, encoding: .utf8) ?? "[]"
        try upsertNoteRow(note, tagsJSON: tagsJSON, on: conn)
        try refreshFTSRow(for: note, on: conn)
        SQLiteSupport.checkpointTruncate(database: conn)
        SQLiteSupport.applyCompleteFileProtection(to: databaseURL)
    }

    private func upsertNoteRow(_ note: Note, tagsJSON: String, on conn: OpaquePointer) throws {
        let sql = """
        INSERT OR REPLACE INTO notes (
            id, title, body, folder_id, tags_json, is_pinned, is_archived,
            paper_tint, boundary, expires_at, reminder_date, ocr_text,
            created_at, updated_at, deleted_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        let stmt = try SQLiteSupport.prepare(sql, on: conn)
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(note.id.uuidString, at: 1, in: stmt)
        try SQLiteSupport.bindText(note.title, at: 2, in: stmt)
        try SQLiteSupport.bindText(note.body, at: 3, in: stmt)
        try SQLiteSupport.bindText(note.folderID?.uuidString, at: 4, in: stmt)
        try SQLiteSupport.bindText(tagsJSON, at: 5, in: stmt)
        sqlite3_bind_int(stmt, 6, note.isPinned ? 1 : 0)
        sqlite3_bind_int(stmt, 7, note.isArchived ? 1 : 0)
        try SQLiteSupport.bindText(note.paperTint.rawValue, at: 8, in: stmt)
        try SQLiteSupport.bindText(note.boundary.rawValue, at: 9, in: stmt)
        bindOptionalDate(note.expiresAt, at: 10, in: stmt)
        bindOptionalDate(note.reminderDate, at: 11, in: stmt)
        try SQLiteSupport.bindText(note.ocrText, at: 12, in: stmt)
        sqlite3_bind_double(stmt, 13, note.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 14, note.updatedAt.timeIntervalSince1970)
        bindOptionalDate(note.deletedAt, at: 15, in: stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw CoreStorageError.databaseError(String(cString: sqlite3_errmsg(conn)))
        }
    }

    private func refreshFTSRow(for note: Note, on conn: OpaquePointer) throws {
        let delStmt = try SQLiteSupport.prepare("DELETE FROM notes_fts WHERE note_id = ?;", on: conn)
        defer { sqlite3_finalize(delStmt) }
        try SQLiteSupport.bindText(note.id.uuidString, at: 1, in: delStmt)
        _ = sqlite3_step(delStmt)

        guard note.deletedAt == nil else { return }
        let insSQL = "INSERT INTO notes_fts (note_id, title, body, tags, ocr_text) VALUES (?, ?, ?, ?, ?);"
        let insStmt = try SQLiteSupport.prepare(insSQL, on: conn)
        defer { sqlite3_finalize(insStmt) }
        try SQLiteSupport.bindText(note.id.uuidString, at: 1, in: insStmt)
        try SQLiteSupport.bindText(note.title, at: 2, in: insStmt)
        try SQLiteSupport.bindText(note.body, at: 3, in: insStmt)
        try SQLiteSupport.bindText(note.tags.joined(separator: " "), at: 4, in: insStmt)
        try SQLiteSupport.bindText(note.ocrText ?? "", at: 5, in: insStmt)
        guard sqlite3_step(insStmt) == SQLITE_DONE else {
            throw CoreStorageError.databaseError(String(cString: sqlite3_errmsg(conn)))
        }
    }

    public func saveSemanticVector(_ vector: [Double], for noteID: UUID) async throws {
        let conn = try requireDB()
        guard try await fetchNote(id: noteID) != nil else { return }
        let json = String(data: try encoder.encode(vector), encoding: .utf8) ?? "[]"
        let stmt = try SQLiteSupport.prepare(
            "INSERT OR REPLACE INTO semantic_vectors (note_id, vector_json) VALUES (?, ?);",
            on: conn
        )
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(noteID.uuidString, at: 1, in: stmt)
        try SQLiteSupport.bindText(json, at: 2, in: stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw CoreStorageError.databaseError(String(cString: sqlite3_errmsg(conn)))
        }
    }

    public func fetchNote(id: UUID) async throws -> Note? {
        let conn = try requireDB()
        let sql = """
        SELECT id, title, body, folder_id, tags_json, is_pinned, is_archived,
               paper_tint, boundary, expires_at, reminder_date, ocr_text,
               created_at, updated_at, deleted_at
        FROM notes WHERE id = ? LIMIT 1;
        """
        let stmt = try SQLiteSupport.prepare(sql, on: conn)
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(id.uuidString, at: 1, in: stmt)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeNoteRow(stmt)
    }

    public func fetchNotes(includeTrashed: Bool = false) async throws -> [Note] {
        let conn = try requireDB()
        let whereClause = includeTrashed ? "" : "WHERE deleted_at IS NULL"
        let sql = """
        SELECT id, title, body, folder_id, tags_json, is_pinned, is_archived,
               paper_tint, boundary, expires_at, reminder_date, ocr_text,
               created_at, updated_at, deleted_at
        FROM notes \(whereClause) ORDER BY is_pinned DESC, updated_at DESC;
        """
        let stmt = try SQLiteSupport.prepare(sql, on: conn)
        defer { sqlite3_finalize(stmt) }
        var results: [Note] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let note = decodeNoteRow(stmt) {
                results.append(note)
            }
        }
        return results
    }

    public func moveToTrash(noteID: UUID, now: Date = Date()) async throws {
        guard var note = try await fetchNote(id: noteID) else {
            throw CoreStorageError.noteNotFound(noteID)
        }
        note.deletedAt = now
        let conn = try requireDB()
        let tagsData = try encoder.encode(note.tags)
        let tagsJSON = String(data: tagsData, encoding: .utf8) ?? "[]"
        try upsertNoteRow(note, tagsJSON: tagsJSON, on: conn)
        try refreshFTSRow(for: note, on: conn)
        try deleteSemanticVector(noteID: noteID, on: conn)
        SQLiteSupport.checkpointTruncate(database: conn)
    }

    public func restoreFromTrash(noteID: UUID) async throws {
        guard var note = try await fetchNote(id: noteID) else {
            throw CoreStorageError.noteNotFound(noteID)
        }
        note.deletedAt = nil
        try await saveNote(note)
    }

    public func purgeExpiredTrash(olderThanDays: Int = 30, now: Date = Date()) async throws -> Int {
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 86_400).timeIntervalSince1970
        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare(
            "SELECT id FROM notes WHERE deleted_at IS NOT NULL AND deleted_at < ?;",
            on: conn
        )
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff)
        var ids: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = SQLiteSupport.columnText(stmt, index: 0), let id = UUID(uuidString: text) {
                ids.append(id)
            }
        }
        for id in ids {
            try await permanentlyDeleteNote(id: id)
        }
        return ids.count
    }

    public func purgeExpiredSelfDestructNotes(now: Date = Date()) async throws -> Int {
        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare(
            "SELECT id FROM notes WHERE expires_at IS NOT NULL AND expires_at <= ?;",
            on: conn
        )
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
        var ids: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = SQLiteSupport.columnText(stmt, index: 0), let id = UUID(uuidString: text) {
                ids.append(id)
            }
        }
        for id in ids {
            try await permanentlyDeleteNote(id: id)
        }
        return ids.count
    }

    public func permanentlyDeleteNote(id: UUID) async throws {
        let conn = try requireDB()
        let tables = [
            ("DELETE FROM notes WHERE id = ?;", id.uuidString),
            ("DELETE FROM notes_fts WHERE note_id = ?;", id.uuidString),
            ("DELETE FROM versions WHERE note_id = ?;", id.uuidString),
            ("DELETE FROM semantic_vectors WHERE note_id = ?;", id.uuidString)
        ]
        for (sql, param) in tables {
            let stmt = try SQLiteSupport.prepare(sql, on: conn)
            defer { sqlite3_finalize(stmt) }
            try SQLiteSupport.bindText(param, at: 1, in: stmt)
            _ = sqlite3_step(stmt)
        }
        SQLiteSupport.checkpointTruncate(database: conn)
        try SQLiteSupport.execute("VACUUM;", on: conn)
        SQLiteSupport.checkpointTruncate(database: conn)
    }
}

public typealias MainDatabase = MainDatabaseStore
