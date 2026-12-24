import CoreSecurity
import Foundation

/// Safe snapshot serializer written to App Group `widget_snapshot.json`.
/// Guarantees ZERO `.vault` notes ever leave the main app boundary.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public let recentTitles: [String]
    public let openTaskCount: Int
    public let generatedAt: Date
}

public actor WidgetSnapshotStore {
    public static let defaultAppGroupID = "group.com.mivaultnotes.shared"
    public static let snapshotFileName = "widget_snapshot.json"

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

    /// Writes the sanitized `.main`-only snapshot atomically to the specified URL.
    public func writeSnapshot(from notes: [Note], tasks: [QuickTask], to fileURL: URL, now: Date = Date()) throws {
        let snapshot = buildSnapshot(from: notes, tasks: tasks, now: now)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        #if os(iOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: [.atomic])
        #endif
    }

    /// Writes the sanitized `.main`-only snapshot into the shared App Group container when available.
    public func writeToAppGroup(
        from notes: [Note],
        tasks: [QuickTask],
        groupID: String = WidgetSnapshotStore.defaultAppGroupID,
        now: Date = Date()
    ) throws {
        guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            return
        }
        let target = containerURL.appendingPathComponent(Self.snapshotFileName)
        try writeSnapshot(from: notes, tasks: tasks, to: target, now: now)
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
