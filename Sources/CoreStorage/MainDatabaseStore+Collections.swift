import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLiteLinux)
import CSQLiteLinux
#endif

extension MainDatabaseStore {
    public func saveVersionSnapshot(_ snapshot: NoteVersionSnapshot) async throws {
        let conn = try requireDB()
        let sql = """
        INSERT OR REPLACE INTO versions (id, note_id, title, body, reason, created_at)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        let stmt = try SQLiteSupport.prepare(sql, on: conn)
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(snapshot.id.uuidString, at: 1, in: stmt)
        try SQLiteSupport.bindText(snapshot.noteID.uuidString, at: 2, in: stmt)
        try SQLiteSupport.bindText(snapshot.title, at: 3, in: stmt)
        try SQLiteSupport.bindText(snapshot.body, at: 4, in: stmt)
        try SQLiteSupport.bindText(snapshot.reason, at: 5, in: stmt)
        sqlite3_bind_double(stmt, 6, snapshot.createdAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw CoreStorageError.databaseError(String(cString: sqlite3_errmsg(conn)))
        }
    }

    public func recordVersionSnapshot(for note: Note, reason: String = "Manual Snapshot") async throws {
        let snapshot = NoteVersionSnapshot(
            noteID: note.id,
            title: note.title,
            body: note.body,
            reason: reason
        )
        try await saveVersionSnapshot(snapshot)
    }

    public func fetchVersionSnapshots(noteID: UUID) async throws -> [NoteVersionSnapshot] {
        let conn = try requireDB()
        let sql = """
        SELECT id, note_id, title, body, reason, created_at
        FROM versions WHERE note_id = ? ORDER BY created_at DESC;
        """
        let stmt = try SQLiteSupport.prepare(sql, on: conn)
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(noteID.uuidString, at: 1, in: stmt)
        var list: [NoteVersionSnapshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let idStr = SQLiteSupport.columnText(stmt, index: 0),
               let id = UUID(uuidString: idStr),
               let nidStr = SQLiteSupport.columnText(stmt, index: 1),
               let nid = UUID(uuidString: nidStr) {
                list.append(NoteVersionSnapshot(
                    id: id,
                    noteID: nid,
                    title: SQLiteSupport.columnText(stmt, index: 2) ?? "",
                    body: SQLiteSupport.columnText(stmt, index: 3) ?? "",
                    reason: SQLiteSupport.columnText(stmt, index: 4) ?? "",
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
                ))
            }
        }
        return list
    }

    public func createFolder(name: String, iconName: String = "folder") async throws -> NoteFolder {
        let existing = try await fetchFolders()
        let folder = NoteFolder(name: name, iconName: iconName, sortOrder: existing.count)
        try await saveFolder(folder)
        return folder
    }

    public func saveFolder(_ folder: NoteFolder) async throws {
        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare(
            "INSERT OR REPLACE INTO folders (id, name, icon_name, sort_order) VALUES (?, ?, ?, ?);",
            on: conn
        )
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(folder.id.uuidString, at: 1, in: stmt)
        try SQLiteSupport.bindText(folder.name, at: 2, in: stmt)
        try SQLiteSupport.bindText(folder.iconName, at: 3, in: stmt)
        sqlite3_bind_int(stmt, 4, Int32(folder.sortOrder))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw CoreStorageError.databaseError(String(cString: sqlite3_errmsg(conn)))
        }
    }

    public func fetchFolders() async throws -> [NoteFolder] {
        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare(
            "SELECT id, name, icon_name, sort_order FROM folders ORDER BY sort_order ASC;",
            on: conn
        )
        defer { sqlite3_finalize(stmt) }
        var list: [NoteFolder] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let idStr = SQLiteSupport.columnText(stmt, index: 0), let id = UUID(uuidString: idStr) {
                list.append(NoteFolder(
                    id: id,
                    name: SQLiteSupport.columnText(stmt, index: 1) ?? "",
                    iconName: SQLiteSupport.columnText(stmt, index: 2) ?? "folder",
                    sortOrder: Int(sqlite3_column_int(stmt, 3))
                ))
            }
        }
        return list
    }

    public func saveTask(_ task: QuickTask) async throws {
        let conn = try requireDB()
        let sql = """
        INSERT OR REPLACE INTO tasks (id, title, is_completed, due_date, recurrence, created_at)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        let stmt = try SQLiteSupport.prepare(sql, on: conn)
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(task.id.uuidString, at: 1, in: stmt)
        try SQLiteSupport.bindText(task.title, at: 2, in: stmt)
        sqlite3_bind_int(stmt, 3, task.isCompleted ? 1 : 0)
        bindOptionalDate(task.dueDate, at: 4, in: stmt)
        try SQLiteSupport.bindText(task.recurrence.rawValue, at: 5, in: stmt)
        sqlite3_bind_double(stmt, 6, task.createdAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw CoreStorageError.databaseError(String(cString: sqlite3_errmsg(conn)))
        }
    }

    public func deleteTask(id: UUID) async throws {
        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare("DELETE FROM tasks WHERE id = ?;", on: conn)
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(id.uuidString, at: 1, in: stmt)
        _ = sqlite3_step(stmt)
    }

    public func fetchTasks() async throws -> [QuickTask] {
        let conn = try requireDB()
        let stmt = try SQLiteSupport.prepare(
            "SELECT id, title, is_completed, due_date, recurrence, created_at FROM tasks ORDER BY created_at DESC;",
            on: conn
        )
        defer { sqlite3_finalize(stmt) }
        var list: [QuickTask] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let idStr = SQLiteSupport.columnText(stmt, index: 0), let id = UUID(uuidString: idStr) {
                let recRaw = SQLiteSupport.columnText(stmt, index: 4) ?? TaskRecurrence.none.rawValue
                list.append(QuickTask(
                    id: id,
                    title: SQLiteSupport.columnText(stmt, index: 1) ?? "",
                    isCompleted: sqlite3_column_int(stmt, 2) != 0,
                    dueDate: optionalDate(stmt, index: 3),
                    recurrence: TaskRecurrence(rawValue: recRaw) ?? .none,
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
                ))
            }
        }
        return list
    }

    public func searchFTS(query: String, limit: Int) async throws -> [MainSearchHit] {
        let tokens = Self.ftsTokens(from: query)
        let boundedLimit = max(1, limit)
        guard !tokens.isEmpty else {
            let active = try await fetchNotes(includeTrashed: false)
            return active.prefix(boundedLimit).map {
                MainSearchHit(
                    id: $0.id,
                    title: $0.title,
                    snippet: String($0.body.prefix(120)),
                    score: 1.0,
                    updatedAt: $0.updatedAt
                )
            }
        }

        let conn = try requireDB()
        let matchExpr = tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
        let sql = """
        SELECT n.id, n.title, n.body, bm25(notes_fts) AS rank_score, n.updated_at
        FROM notes_fts
        JOIN notes n ON n.id = notes_fts.note_id
        WHERE notes_fts MATCH ? AND n.deleted_at IS NULL
        ORDER BY rank_score ASC, n.updated_at DESC
        LIMIT ?;
        """
        let stmt = try SQLiteSupport.prepare(sql, on: conn)
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(matchExpr, at: 1, in: stmt)
        sqlite3_bind_int(stmt, 2, Int32(boundedLimit))

        var hits: [MainSearchHit] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let idStr = SQLiteSupport.columnText(stmt, index: 0), let id = UUID(uuidString: idStr) {
                let title = SQLiteSupport.columnText(stmt, index: 1) ?? ""
                let body = SQLiteSupport.columnText(stmt, index: 2) ?? ""
                let bm25Rank = sqlite3_column_double(stmt, 3)
                let updated = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                hits.append(MainSearchHit(
                    id: id,
                    title: title,
                    snippet: String(body.prefix(120)),
                    score: max(0.1, 10.0 - bm25Rank),
                    updatedAt: updated
                ))
            }
        }
        return hits
    }

    public func fetchSemanticCandidates() async throws -> [SemanticCandidate] {
        let conn = try requireDB()
        let sql = """
        SELECT n.id, n.title, n.body, COALESCE(s.vector_json, '[]'), n.updated_at
        FROM notes n
        LEFT JOIN semantic_vectors s ON n.id = s.note_id
        WHERE n.deleted_at IS NULL;
        """
        let stmt = try SQLiteSupport.prepare(sql, on: conn)
        defer { sqlite3_finalize(stmt) }
        var list: [SemanticCandidate] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let idStr = SQLiteSupport.columnText(stmt, index: 0),
               let id = UUID(uuidString: idStr),
               let vecStr = SQLiteSupport.columnText(stmt, index: 3),
               let vecData = vecStr.data(using: .utf8),
               let vec = try? decoder.decode([Double].self, from: vecData) {
                let title = SQLiteSupport.columnText(stmt, index: 1) ?? ""
                let body = SQLiteSupport.columnText(stmt, index: 2) ?? ""
                let updated = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                list.append(SemanticCandidate(
                    noteID: id,
                    title: title,
                    snippet: String(body.prefix(120)),
                    vector: vec,
                    updatedAt: updated
                ))
            }
        }
        return list
    }

    internal func deleteSemanticVector(noteID: UUID, on conn: OpaquePointer) throws {
        let stmt = try SQLiteSupport.prepare("DELETE FROM semantic_vectors WHERE note_id = ?;", on: conn)
        defer { sqlite3_finalize(stmt) }
        try SQLiteSupport.bindText(noteID.uuidString, at: 1, in: stmt)
        _ = sqlite3_step(stmt)
    }

    internal func bindOptionalDate(_ date: Date?, at index: Int32, in stmt: OpaquePointer) {
        if let date {
            sqlite3_bind_double(stmt, index, date.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    internal func optionalDate(_ stmt: OpaquePointer, index: Int32) -> Date? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
    }

    internal func decodeNoteRow(_ stmt: OpaquePointer) -> Note? {
        guard let idStr = SQLiteSupport.columnText(stmt, index: 0), let id = UUID(uuidString: idStr) else {
            return nil
        }
        let tagsData = (SQLiteSupport.columnText(stmt, index: 4) ?? "[]").data(using: .utf8) ?? Data()
        let tags = (try? decoder.decode([String].self, from: tagsData)) ?? []
        let folderID = SQLiteSupport.columnText(stmt, index: 3).flatMap { UUID(uuidString: $0) }
        let tintRaw = SQLiteSupport.columnText(stmt, index: 7) ?? PaperTint.defaultPaper.rawValue
        let boundaryRaw = SQLiteSupport.columnText(stmt, index: 8) ?? NoteBoundary.main.rawValue
        return Note(
            id: id,
            title: SQLiteSupport.columnText(stmt, index: 1) ?? "",
            body: SQLiteSupport.columnText(stmt, index: 2) ?? "",
            folderID: folderID,
            tags: tags,
            isPinned: sqlite3_column_int(stmt, 5) != 0,
            isArchived: sqlite3_column_int(stmt, 6) != 0,
            paperTint: PaperTint(rawValue: tintRaw) ?? .defaultPaper,
            boundary: NoteBoundary(rawValue: boundaryRaw) ?? .main,
            expiresAt: optionalDate(stmt, index: 9),
            reminderDate: optionalDate(stmt, index: 10),
            ocrText: SQLiteSupport.columnText(stmt, index: 11),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13)),
            deletedAt: optionalDate(stmt, index: 14)
        )
    }

    private static func ftsTokens(from query: String) -> [String] {
        query.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
