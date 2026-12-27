import CoreSecurity
import Foundation

/// Persisted snapshot payload stored atomically on disk for `MainDatabase`.
private struct MainDatabaseSnapshot: Codable, Sendable {
    var notes: [UUID: Note]
    var semanticVectors: [UUID: [Double]]
    var folders: [UUID: NoteFolder]
    var tasks: [UUID: QuickTask]
    var versions: [UUID: [NoteVersionSnapshot]]
}

/// Physically isolated store for unlocked (`.main`) notes, folders, tasks, versions, and trash.
/// When initialized with `storageURL`, persists atomically with `NSFileProtectionComplete` on iOS.
/// Strictly excludes all `.vault` notes.
public actor MainDatabase: MainNoteStoring, MainSearchableStore {
    private var notes: [UUID: Note] = [:]
    private var semanticVectors: [UUID: [Double]] = [:]
    private var folders: [UUID: NoteFolder] = [:]
    private var tasks: [UUID: QuickTask] = [:]
    private var versions: [UUID: [NoteVersionSnapshot]] = [:]
    private let storageURL: URL?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let loadError: String?

    public init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        var detectedError: String?
        if let storageURL, FileManager.default.fileExists(atPath: storageURL.path) {
            do {
                let data = try Data(contentsOf: storageURL)
                let decoded = try JSONDecoder().decode(MainDatabaseSnapshot.self, from: data)
                self.notes = decoded.notes
                self.semanticVectors = decoded.semanticVectors
                self.folders = decoded.folders
                self.tasks = decoded.tasks
                self.versions = decoded.versions
            } catch {
                detectedError = "Stored notes database could not be read: \(error.localizedDescription)"
            }
        }
        self.loadError = detectedError
    }

    public var persistenceLoadError: String? {
        loadError
    }

    private func persist() throws {
        if let loadError {
            throw CoreStorageError.databaseError(loadError)
        }
        guard let storageURL else { return }
        let directory = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let snapshot = MainDatabaseSnapshot(
            notes: notes,
            semanticVectors: semanticVectors,
            folders: folders,
            tasks: tasks,
            versions: versions
        )
        let data = try encoder.encode(snapshot)
        #if os(iOS)
        try data.write(to: storageURL, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: storageURL, options: [.atomic])
        #endif
    }

    public func saveNote(_ note: Note) async throws {
        if let loadError {
            throw CoreStorageError.databaseError(loadError)
        }
        guard note.boundary == .main else {
            throw CoreStorageError.invalidBoundary(expected: .main, actual: note.boundary)
        }
        let previous = notes[note.id]
        notes[note.id] = note
        do {
            try persist()
        } catch {
            notes[note.id] = previous
            throw error
        }
    }

    public func saveSemanticVector(_ vector: [Double], for noteID: UUID) async throws {
        guard notes[noteID] != nil else { return }
        let previous = semanticVectors[noteID]
        semanticVectors[noteID] = vector
        do {
            try persist()
        } catch {
            semanticVectors[noteID] = previous
            throw error
        }
    }

    public func fetchNote(id: UUID) async throws -> Note? {
        if let loadError {
            throw CoreStorageError.databaseError(loadError)
        }
        return notes[id]
    }

    public func fetchAllNotes(includeDeleted: Bool = false) async throws -> [Note] {
        if let loadError {
            throw CoreStorageError.databaseError(loadError)
        }
        return notes.values
            .filter { includeDeleted || $0.deletedAt == nil }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func moveToTrash(noteID: UUID, now: Date = Date()) async throws {
        guard var note = notes[noteID] else { throw CoreStorageError.noteNotFound(noteID) }
        note.deletedAt = now
        notes[noteID] = note
        semanticVectors.removeValue(forKey: noteID)
        try persist()
    }

    public func restoreFromTrash(noteID: UUID) async throws {
        guard var note = notes[noteID] else { throw CoreStorageError.noteNotFound(noteID) }
        note.deletedAt = nil
        notes[noteID] = note
        try persist()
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

    /// Permanently deletes note, semantic vectors, and version snapshots.
    public func permanentlyDeleteNote(id: UUID) async throws {
        notes.removeValue(forKey: id)
        semanticVectors.removeValue(forKey: id)
        versions.removeValue(forKey: id)
        try persist()
    }

    public func saveVersionSnapshot(_ snapshot: NoteVersionSnapshot) async throws {
        versions[snapshot.noteID, default: []].append(snapshot)
        try persist()
    }

    public func fetchVersions(noteID: UUID) async throws -> [NoteVersionSnapshot] {
        (versions[noteID] ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    public func saveFolder(_ folder: NoteFolder) async throws {
        folders[folder.id] = folder
        try persist()
    }

    public func fetchFolders() async throws -> [NoteFolder] {
        folders.values.sorted { $0.sortOrder < $1.sortOrder }
    }

    public func saveTask(_ task: QuickTask) async throws {
        tasks[task.id] = task
        try persist()
    }

    public func deleteTask(id: UUID) async throws {
        tasks.removeValue(forKey: id)
        try persist()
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
            let tagText = note.tags.joined(separator: " ")
            let haystack = "\(note.title) \(note.body) \(tagText) \(note.ocrText ?? "")".lowercased()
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

/// Physically separate encrypted Vault blob store.
/// Stores ONLY AES-256-GCM ciphertexts—zero plaintext metadata or search indexes on disk.
public actor VaultDatabase: VaultSearchableStore {
    private var encryptedBlobs: [UUID: Data] = [:]
    private let crypto: any VaultCryptoProviding
    private let sessionManager: VaultSessionManager
    private let rootKey: Data
    private let storageURL: URL?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let loadError: String?

    public init(
        crypto: any VaultCryptoProviding = PlatformVaultCrypto(),
        sessionManager: VaultSessionManager,
        rootKey: Data,
        storageURL: URL? = nil
    ) {
        self.crypto = crypto
        self.sessionManager = sessionManager
        self.rootKey = rootKey
        self.storageURL = storageURL
        var detectedError: String?
        if let storageURL, FileManager.default.fileExists(atPath: storageURL.path) {
            do {
                let data = try Data(contentsOf: storageURL)
                let decoded = try JSONDecoder().decode([UUID: Data].self, from: data)
                self.encryptedBlobs = decoded
            } catch {
                detectedError = "Encrypted Vault store could not be read: \(error.localizedDescription)"
            }
        }
        self.loadError = detectedError
    }

    public var persistenceLoadError: String? {
        loadError
    }

    private func persist() throws {
        if let loadError {
            throw CoreStorageError.databaseError(loadError)
        }
        guard let storageURL else { return }
        let directory = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(encryptedBlobs)
        #if os(iOS)
        try data.write(to: storageURL, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: storageURL, options: [.atomic])
        #endif
    }

    public func saveEncryptedNote(_ note: Note, grant: VaultAccessGrant) async throws {
        if let loadError {
            throw CoreStorageError.databaseError(loadError)
        }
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
        let previous = encryptedBlobs[vaultNote.id]
        encryptedBlobs[vaultNote.id] = try crypto.seal(plaintext, key: noteKey, associatedData: aad)
        do {
            try persist()
        } catch {
            encryptedBlobs[vaultNote.id] = previous
            throw error
        }
    }

    public func fetchDecryptedNotes(grant: VaultAccessGrant) async throws -> [Note] {
        if let loadError {
            throw CoreStorageError.databaseError(loadError)
        }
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
        try persist()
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
