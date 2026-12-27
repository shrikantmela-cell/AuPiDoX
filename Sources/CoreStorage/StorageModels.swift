import CoreSecurity
import Foundation

/// Storage boundary marker for every note record.
public enum NoteBoundary: String, Codable, Sendable, CaseIterable {
    case main
    case vault
}

/// Self-destruct expiration options for ephemeral notes (e.g., OTPs, temporary codes).
public enum SelfDestructTimer: Int, Codable, Sendable, CaseIterable {
    case oneHour = 3600
    case twentyFourHours = 86400
    case sevenDays = 604800

    public var label: String {
        switch self {
        case .oneHour: return "1 Hour"
        case .twentyFourHours: return "24 Hours"
        case .sevenDays: return "7 Days"
        }
    }
}

/// Core paper tint options matching the Mi-inspired editor aesthetic.
public enum PaperTint: String, Codable, Sendable, CaseIterable {
    case defaultPaper
    case warmCream
    case mint
    case sky
    case oledBlack
    case proRoseGold
}

/// Recurrence cadence for standalone QuickTasks.
public enum TaskRecurrence: String, Codable, Sendable, CaseIterable {
    case none
    case daily
    case weekly
    case monthly

    public var displayLabel: String {
        switch self {
        case .none: return "Once"
        case .daily: return "Daily"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        }
    }
}

/// Primary note model shared across CoreStorage and CoreSearch.
public struct Note: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var body: String
    public var folderID: UUID?
    public var tags: [String]
    public var isPinned: Bool
    public var isArchived: Bool
    public var paperTint: PaperTint
    public var boundary: NoteBoundary
    public var expiresAt: Date?
    public var reminderDate: Date?
    public var ocrText: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        body: String,
        folderID: UUID? = nil,
        tags: [String] = [],
        isPinned: Bool = false,
        isArchived: Bool = false,
        paperTint: PaperTint = .defaultPaper,
        boundary: NoteBoundary = .main,
        expiresAt: Date? = nil,
        reminderDate: Date? = nil,
        ocrText: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.folderID = folderID
        self.tags = tags
        self.isPinned = isPinned
        self.isArchived = isArchived
        self.paperTint = paperTint
        self.boundary = boundary
        self.expiresAt = expiresAt
        self.reminderDate = reminderDate
        self.ocrText = ocrText
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}

public struct NoteFolder: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var iconName: String
    public var sortOrder: Int

    public init(id: UUID = UUID(), name: String, iconName: String = "folder", sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.sortOrder = sortOrder
    }
}

public struct QuickTask: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var isCompleted: Bool
    public var dueDate: Date?
    public var recurrence: TaskRecurrence
    public var createdAt: Date

    public var recurrenceRule: String? {
        recurrence == .none ? nil : recurrence.rawValue
    }

    public init(
        id: UUID = UUID(),
        title: String,
        isCompleted: Bool = false,
        dueDate: Date? = nil,
        recurrence: TaskRecurrence = .none,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.isCompleted = isCompleted
        self.dueDate = dueDate
        self.recurrence = recurrence
        self.createdAt = createdAt
    }
}

public struct NoteVersionSnapshot: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let noteID: UUID
    public let title: String
    public let body: String
    public let reason: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        noteID: UUID,
        title: String,
        body: String,
        reason: String = "Auto Snapshot",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.noteID = noteID
        self.title = title
        self.body = body
        self.reason = reason
        self.createdAt = createdAt
    }
}

public struct MainSearchHit: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let snippet: String
    public let score: Double
    public let updatedAt: Date

    public init(id: UUID, title: String, snippet: String, score: Double, updatedAt: Date) {
        self.id = id
        self.title = title
        self.snippet = snippet
        self.score = score
        self.updatedAt = updatedAt
    }
}

public struct SemanticCandidate: Sendable, Equatable {
    public let noteID: UUID
    public let title: String
    public let snippet: String
    public let vector: [Double]
    public let updatedAt: Date

    public init(noteID: UUID, title: String, snippet: String, vector: [Double], updatedAt: Date) {
        self.noteID = noteID
        self.title = title
        self.snippet = snippet
        self.vector = vector
        self.updatedAt = updatedAt
    }
}

/// Narrow read-only search contract exposed to `MainSearchService`.
/// Strictly excludes any Vault methods or `VaultAccessGrant`.
public protocol MainSearchableStore: Sendable {
    func searchFTS(query: String, limit: Int) async throws -> [MainSearchHit]
    func fetchSemanticCandidates() async throws -> [SemanticCandidate]
}

/// Read contract for `EphemeralVaultSearchService`, requiring a valid `VaultAccessGrant`.
public protocol VaultSearchableStore: Sendable {
    func fetchDecryptedNotes(grant: VaultAccessGrant) async throws -> [Note]
}

public protocol MainNoteStoring: Sendable {
    func saveNote(_ note: Note) async throws
    func fetchNote(id: UUID) async throws -> Note?
    func fetchNotes(includeTrashed: Bool) async throws -> [Note]
    func fetchAllNotes(includeDeleted: Bool) async throws -> [Note]
    func moveToTrash(noteID: UUID, now: Date) async throws
    func restoreFromTrash(noteID: UUID) async throws
    func purgeExpiredTrash(olderThanDays: Int, now: Date) async throws -> Int
    func purgeExpiredSelfDestructNotes(now: Date) async throws -> Int
    func permanentlyDeleteNote(id: UUID) async throws
    func saveVersionSnapshot(_ snapshot: NoteVersionSnapshot) async throws
    func recordVersionSnapshot(for note: Note, reason: String) async throws
    func fetchVersionSnapshots(noteID: UUID) async throws -> [NoteVersionSnapshot]
    func fetchVersions(noteID: UUID) async throws -> [NoteVersionSnapshot]
    func createFolder(name: String, iconName: String) async throws -> NoteFolder
    func saveFolder(_ folder: NoteFolder) async throws
    func fetchFolders() async throws -> [NoteFolder]
    func saveTask(_ task: QuickTask) async throws
    func deleteTask(id: UUID) async throws
    func fetchTasks() async throws -> [QuickTask]
}

public extension MainNoteStoring {
    func moveToTrash(noteID: UUID) async throws {
        try await moveToTrash(noteID: noteID, now: Date())
    }

    func recordVersionSnapshot(for note: Note) async throws {
        try await recordVersionSnapshot(for: note, reason: "Manual Snapshot")
    }

    func createFolder(name: String) async throws -> NoteFolder {
        try await createFolder(name: name, iconName: "folder")
    }

    func fetchAllNotes(includeDeleted: Bool = false) async throws -> [Note] {
        try await fetchNotes(includeTrashed: includeDeleted)
    }

    func fetchVersions(noteID: UUID) async throws -> [NoteVersionSnapshot] {
        try await fetchVersionSnapshots(noteID: noteID)
    }
}

public enum CoreStorageError: Error, Equatable, Sendable {
    case invalidBoundary(expected: NoteBoundary, actual: NoteBoundary)
    case noteNotFound(UUID)
    case vaultLocked
    case databaseError(String)
    case backupVerificationFailed
}
