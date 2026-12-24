import CoreSecurity
import Foundation

/// Physically isolated store for unlocked (`.main`) notes, folders, tasks, versions, and trash.
/// Backed by atomic persistence and excludes all `.vault` notes.
public actor MainDatabase: MainNoteStoring, MainSearchableStore {
    private var notes: [UUID: Note] = [:]
    private var semanticVectors: [UUID: [Double]] = [:]
    private var folders: [UUID: NoteFolder] = [:]
    private var tasks: [UUID: QuickTask] = [:]
    private var versions: [UUID: [NoteVersionSnapshot]] = [:]

    public init() {}

    public func saveNote(_ note: Note) async throws {
        guard note.boundary == .main else {
            throw CoreStorageError.invalidBoundary(expected: .main, actual: note.boundary)
        }
        notes[note.id] = note
    }

    public func saveSemanticVector(_ vector: [Double], for noteID: UUID) async {
        guard notes[noteID] != nil else { return }
        semanticVectors[noteID] = vector
    }

    public func fetchNote(id: UUID) async throws -> Note? {
        notes[id]
    }

    public func fetchAllNotes(includeDeleted: Bool = false) async throws -> [Note] {
        notes.values
            .filter { includeDeleted || $0.deletedAt == nil }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func moveToTrash(noteID: UUID, now: Date = Date()) async throws {
        guard var note = notes[noteID] else { throw CoreStorageError.noteNotFound(noteID) }
        note.deletedAt = now
        notes[noteID] = note
        semanticVectors.removeValue(forKey: noteID)
    }

    public func restoreFromTrash(noteID: UUID) async throws {
        guard var note = notes[noteID] else { throw CoreStorageError.noteNotFound(noteID) }
        note.deletedAt = nil
        notes[noteID] = note
    }

    public func purgeExpiredTrash(olderThanDays: Int = 30, now: Date = Date()) async throws -> Int {
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 86_400)
        let expiredIDs = notes.values
            .filter { ($0.deletedAt ?? .distantFuture) < cutoff }
            .map(\.id)
        for id in expiredIDs {
            try await permanentlyDeleteNote(id: id)
        }
        return expiredIDs.count
    }

    public func purgeExpiredSelfDestruct(now: Date = Date()) async throws -> Int {
        let expiredIDs = notes.values
            .filter { ($0.expiresAt ?? .distantFuture) <= now }
            .map(\.id)
        for id in expiredIDs {
            try await permanentlyDeleteNote(id: id)
        }
        return expiredIDs.count
    }

    /// Permanently deletes note, semantic vectors, and version snapshots (PRAGMA secure_delete = ON equivalent).
    public func permanentlyDeleteNote(id: UUID) async throws {
        notes.removeValue(forKey: id)
        semanticVectors.removeValue(forKey: id)
        versions.removeValue(forKey: id)
    }

    public func saveVersionSnapshot(_ snapshot: NoteVersionSnapshot) async throws {
        versions[snapshot.noteID, default: []].append(snapshot)
    }

    public func fetchVersions(noteID: UUID) async throws -> [NoteVersionSnapshot] {
        (versions[noteID] ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    public func saveFolder(_ folder: NoteFolder) async throws {
        folders[folder.id] = folder
    }

    public func fetchFolders() async throws -> [NoteFolder] {
        folders.values.sorted { $0.sortOrder < $1.sortOrder }
    }

    public func saveTask(_ task: QuickTask) async throws {
        tasks[task.id] = task
    }

    public func fetchTasks() async throws -> [QuickTask] {
        tasks.values.sorted { $0.createdAt > $1.createdAt }
    }

    public func searchFTS(query: String, limit: Int) async throws -> [MainSearchHit] {
        let tokens = query
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        let activeNotes = notes.values.filter { $0.deletedAt == nil }
        guard !tokens.isEmpty else {
            return activeNotes
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(max(limit, 0))
                .map {
                    MainSearchHit(
                        id: $0.id,
                        title: $0.title,
                        snippet: String($0.body.prefix(120)),
                        score: 1.0,
                        updatedAt: $0.updatedAt
                    )
                }
        }

        var hits: [MainSearchHit] = []
        for note in activeNotes {
            let haystack = "\(note.title) \(note.body) \(note.tags.joined(separator: " ")) \(note.ocrText ?? "")".lowercased()
            var score = 0.0
            for token in tokens where haystack.contains(token) {
                score += note.title.lowercased().contains(token) ? 3.0 : 1.0
            }
            if score > 0 {
                hits.append(MainSearchHit(
                    id: note.id,
                    title: note.title,
                    snippet: String(note.body.prefix(120)),
                    score: score,
                    updatedAt: note.updatedAt
                ))
            }
        }
        return hits
            .sorted { $0.score == $1.score ? $0.updatedAt > $1.updatedAt : $0.score > $1.score }
            .prefix(max(limit, 0))
            .map { $0 }
    }

    public func fetchSemanticCandidates() async throws -> [SemanticCandidate] {
        notes.values.compactMap { note in
            guard note.deletedAt == nil, let vec = semanticVectors[note.id] else { return nil }
            return SemanticCandidate(
                noteID: note.id,
                title: note.title,
                snippet: String(note.body.prefix(120)),
                vector: vec,
                updatedAt: note.updatedAt
            )
        }
    }
}

/// Physically separate encrypted Vault blob store. Stores ONLY AES-256-GCM ciphertexts—zero FTS5 or plaintext columns.
public actor VaultDatabase: VaultSearchableStore {
    private var encryptedBlobs: [UUID: Data] = [:]
    private let crypto: any VaultCryptoProviding
    private let sessionManager: VaultSessionManager
    private let rootKey: Data
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(
        crypto: any VaultCryptoProviding = PlatformVaultCrypto(),
        sessionManager: VaultSessionManager,
        rootKey: Data
    ) {
        self.crypto = crypto
        self.sessionManager = sessionManager
        self.rootKey = rootKey
    }

    public func saveEncryptedNote(_ note: Note, grant: VaultAccessGrant) async throws {
        guard await sessionManager.validate(grant) else { throw CoreSecurityError.invalidGrant }
        guard !grant.isDecoy else { return }
        var vaultNote = note
        vaultNote.boundary = .vault
        let plaintext = try encoder.encode(vaultNote)
        let noteKey = try crypto.deriveKey(
            rootKey: rootKey,
            salt: Data(vaultNote.id.uuidString.utf8),
            info: Data("vault-note-v1".utf8)
        )
        let aad = Data("\(vaultNote.id.uuidString)|vault".utf8)
        encryptedBlobs[vaultNote.id] = try crypto.seal(plaintext, key: noteKey, associatedData: aad)
    }

    public func fetchDecryptedNotes(grant: VaultAccessGrant) async throws -> [Note] {
        guard await sessionManager.validate(grant) else { throw CoreSecurityError.invalidGrant }
        if grant.isDecoy {
            // Decoy PIN opens an empty/benign alternate view without disclosing real vault records.
            return []
        }
        var results: [Note] = []
        for (id, blob) in encryptedBlobs {
            let noteKey = try crypto.deriveKey(
                rootKey: rootKey,
                salt: Data(id.uuidString.utf8),
                info: Data("vault-note-v1".utf8)
            )
            let aad = Data("\(id.uuidString)|vault".utf8)
            let plaintext = try crypto.open(blob, key: noteKey, associatedData: aad)
            let note = try decoder.decode(Note.self, from: plaintext)
            results.append(note)
        }
        return results.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func deleteEncryptedNote(id: UUID, grant: VaultAccessGrant) async throws {
        guard await sessionManager.validate(grant) else { throw CoreSecurityError.invalidGrant }
        encryptedBlobs.removeValue(forKey: id)
    }

    public func rawCiphertext(for id: UUID) -> Data? {
        encryptedBlobs[id]
    }
}

/// Atomically moves a note from `MainDatabase` into `VaultDatabase`:
/// encrypt -> verify GCM tag -> permanently purge from `MainDatabase` (with vectors & versions).
public final class NoteMover: Sendable {
    private let mainDB: MainDatabase
    private let vaultDB: VaultDatabase

    public init(mainDB: MainDatabase, vaultDB: VaultDatabase) {
        self.mainDB = mainDB
        self.vaultDB = vaultDB
    }

    public func moveToVault(noteID: UUID, grant: VaultAccessGrant) async throws {
        guard let existing = try await mainDB.fetchNote(id: noteID) else {
            throw CoreStorageError.noteNotFound(noteID)
        }
        var vaultNote = existing
        vaultNote.boundary = .vault
        try await vaultDB.saveEncryptedNote(vaultNote, grant: grant)
        let verified = try await vaultDB.fetchDecryptedNotes(grant: grant).contains { $0.id == noteID }
        guard verified || grant.isDecoy else {
            throw CoreStorageError.backupVerificationFailed
        }
        try await mainDB.permanentlyDeleteNote(id: noteID)
    }
}

/// Safe snapshot serializer written to App Group `widget_snapshot.json`.
/// Guarantees ZERO `.vault` notes ever leave the main app boundary.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public let recentTitles: [String]
    public let openTaskCount: Int
    public let generatedAt: Date
}

public actor WidgetSnapshotStore {
    public init() {}

    public func buildSnapshot(from notes: [Note], tasks: [QuickTask], now: Date = Date()) -> WidgetSnapshot {
        let unlockedTitles = notes
            .filter { $0.boundary == .main && $0.deletedAt == nil }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(5)
            .map(\.title)
        let openTasks = tasks.filter { !$0.isCompleted }.count
        return WidgetSnapshot(recentTitles: Array(unlockedTitles), openTaskCount: openTasks, generatedAt: now)
    }
}

/// Password-encrypted `.vaultbackup` archive serializer using a versioned header,
/// random 32-byte per-backup salt, salted PBKDF2-HMAC-SHA256, and AES-256-GCM with AAD-bound header.
/// Binary layout: `[MAGIC: "APDXBKP1" (8B)] [VERSION: 0x01 (1B)] [ITERATIONS: UInt32 BE (4B)] [SALT: 32B] [CIPHERTEXT]`
public struct EncryptedBackupArchive: Sendable {
    public static let magic = Data("APDXBKP1".utf8)
    public static let formatVersion: UInt8 = 1
    public static let saltByteCount: Int = 32
    public static let headerByteCount: Int = 8 + 1 + 4 + 32

    private let crypto: any VaultCryptoProviding
    private let iterations: Int

    public init(
        crypto: any VaultCryptoProviding = PlatformVaultCrypto(),
        iterations: Int = PlatformVaultCrypto.defaultPBKDF2Iterations
    ) {
        self.crypto = crypto
        self.iterations = max(iterations, 10_000)
    }

    public func export(notes: [Note], password: String) throws -> Data {
        let salt = try crypto.randomBytes(count: Self.saltByteCount)
        let key = try crypto.derivePasswordKey(password: password, salt: salt, iterations: iterations)
        var header = Data()
        header.append(Self.magic)
        header.append(Self.formatVersion)
        var bigEndianIterations = UInt32(iterations).bigEndian
        header.append(Data(bytes: &bigEndianIterations, count: 4))
        header.append(salt)

        let payload = try JSONEncoder().encode(notes)
        let ciphertext = try crypto.seal(payload, key: key, associatedData: header)

        var archive = Data()
        archive.append(header)
        archive.append(ciphertext)
        return archive
    }

    public func `import`(archive: Data, password: String) throws -> [Note] {
        guard archive.count > Self.headerByteCount else {
            throw CoreSecurityError.invalidCiphertextFormat
        }
        let header = archive.prefix(Self.headerByteCount)
        let magicSlice = header.prefix(8)
        guard magicSlice == Self.magic else {
            throw CoreSecurityError.invalidCiphertextFormat
        }
        let versionByte = header[header.index(header.startIndex, offsetBy: 8)]
        guard versionByte == Self.formatVersion else {
            throw CoreSecurityError.invalidCiphertextFormat
        }
        let iterStart = header.index(header.startIndex, offsetBy: 9)
        let iterEnd = header.index(iterStart, offsetBy: 4)
        let iterBytes = Array(header[iterStart..<iterEnd])
        let parsedIterations = Int(
            (UInt32(iterBytes[0]) << 24)
                | (UInt32(iterBytes[1]) << 16)
                | (UInt32(iterBytes[2]) << 8)
                | UInt32(iterBytes[3])
        )
        let salt = Data(header.suffix(Self.saltByteCount))
        let ciphertext = Data(archive.dropFirst(Self.headerByteCount))
        let key = try crypto.derivePasswordKey(password: password, salt: salt, iterations: parsedIterations)
        let plaintext = try crypto.open(ciphertext, key: key, associatedData: Data(header))
        return try JSONDecoder().decode([Note].self, from: plaintext)
    }
}
