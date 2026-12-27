import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLiteLinux)
import CSQLiteLinux
#endif

internal enum SQLiteSupport {
    static let transientDestructor: sqlite3_destructor_type? = {
        #if canImport(CSQLiteLinux)
        return csqlite_transient()
        #else
        return unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        #endif
    }()

    static func openDatabase(at url: URL) throws -> OpaquePointer {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard code == SQLITE_OK, let db = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(code))"
            if let handle { sqlite3_close(handle) }
            throw CoreStorageError.databaseError(msg)
        }
        applyCompleteFileProtection(to: url)
        return db
    }

    static func applyCompleteFileProtection(to url: URL) {
        #if os(iOS) || os(tvOS) || os(watchOS)
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        for path in paths where FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: path
            )
        }
        _ = NSFileProtectionComplete
        #endif
    }

    static func execute(_ sql: String, on db: OpaquePointer) throws {
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errPtr)
            throw CoreStorageError.databaseError(msg)
        }
    }

    static func prepare(_ sql: String, on db: OpaquePointer) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let compiled = stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw CoreStorageError.databaseError(msg)
        }
        return compiled
    }

    static func bindText(_ value: String?, at index: Int32, in stmt: OpaquePointer) throws {
        let rc: Int32
        if let value {
            rc = value.withCString { cStr in
                sqlite3_bind_text(stmt, index, cStr, -1, transientDestructor)
            }
        } else {
            rc = sqlite3_bind_null(stmt, index)
        }
        guard rc == SQLITE_OK else {
            throw CoreStorageError.databaseError("bindText failed (\(rc))")
        }
    }

    static func bindBlob(_ data: Data, at index: Int32, in stmt: OpaquePointer) throws {
        let rc: Int32 = data.withUnsafeBytes { raw in
            if data.isEmpty {
                return sqlite3_bind_blob(stmt, index, nil, 0, transientDestructor)
            }
            return sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), transientDestructor)
        }
        guard rc == SQLITE_OK else {
            throw CoreStorageError.databaseError("bindBlob failed (\(rc))")
        }
    }

    static func columnText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    static func columnBlob(_ stmt: OpaquePointer, index: Int32) -> Data {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_blob(stmt, index) else {
            return Data()
        }
        let length = Int(sqlite3_column_bytes(stmt, index))
        return Data(bytes: ptr, count: max(length, 0))
    }

    static func checkpointTruncate(db: OpaquePointer) {
        _ = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
    }
}
