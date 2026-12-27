import CoreSecurity
import Foundation

private struct BackupBundlePayload: Codable, Sendable {
    let mainNotes: [Note]
    let vaultNotes: [Note]
    let folders: [NoteFolder]
    let tasks: [QuickTask]
    let exportedAt: Date
}

private struct MarkdownExportMetadata: Codable, Sendable {
    let appName: String
    let exportedAt: Date
    let noteCount: Int
    let includesVaultNotes: Bool
}

/// Password-encrypted `.vaultbackup` archive serializer and open PKZIP Markdown+JSON exporter.
/// Binary `.vaultbackup` layout: `[MAGIC: 8B][VERSION: 1B][ITERATIONS: UInt32 BE][SALT: 32B][AES-256-GCM]`.
public final class BackupExportService: Sendable {
    public static let magic = Data("APDXBKP1".utf8)
    public static let legacyMagic = Data("MVBK0001".utf8)
    public static let formatVersion: UInt8 = 1
    public static let saltByteCount: Int = 32
    public static let headerByteCount: Int = 8 + 1 + 4 + 32

    private let mainStore: MainDatabaseStore?
    private let vaultStore: VaultDatabaseStore?
    private let crypto: VaultCrypto
    private let iterations: Int

    public init(
        mainStore: MainDatabaseStore? = nil,
        vaultStore: VaultDatabaseStore? = nil,
        crypto: any VaultCryptoProviding = VaultCrypto(),
        iterations: Int = 100_000
    ) {
        self.mainStore = mainStore
        self.vaultStore = vaultStore
        self.crypto = (crypto as? VaultCrypto) ?? VaultCrypto()
        self.iterations = max(iterations, 10_000)
    }

    public func exportVaultBackup(passphrase: String, grant: VaultAccessGrant?) async throws -> Data {
        guard !passphrase.isEmpty else {
            throw CoreStorageError.backupVerificationFailed
        }
        let mainNotes = try await mainStore?.fetchNotes(includeTrashed: false) ?? []
        let folders = try await mainStore?.fetchFolders() ?? []
        let tasks = try await mainStore?.fetchTasks() ?? []
        let vaultNotes: [Note]
        if let grant, grant.isValid, let vaultStore {
            vaultNotes = try await vaultStore.fetchDecryptedNotes(grant: grant)
        } else {
            vaultNotes = []
        }

        let payload = BackupBundlePayload(
            mainNotes: mainNotes,
            vaultNotes: vaultNotes,
            folders: folders,
            tasks: tasks,
            exportedAt: Date()
        )
        return try sealVaultBackupPayload(payload, passphrase: passphrase)
    }

    public func importVaultBackup(
        _ archive: Data,
        passphrase: String,
        grant: VaultAccessGrant?
    ) async throws -> [Note] {
        let payload = try openVaultBackupPayload(archive, passphrase: passphrase)
        if let mainStore {
            for folder in payload.folders {
                try await mainStore.saveFolder(folder)
            }
            for task in payload.tasks {
                try await mainStore.saveTask(task)
            }
            for note in payload.mainNotes {
                var mainNote = note
                mainNote.boundary = .main
                try await mainStore.saveNote(mainNote)
            }
        }
        if !payload.vaultNotes.isEmpty {
            guard let grant, grant.isValid, let vaultStore else {
                throw CoreStorageError.vaultLocked
            }
            for note in payload.vaultNotes {
                var vaultNote = note
                vaultNote.boundary = .vault
                try await vaultStore.saveVaultNote(vaultNote, grant: grant)
            }
        }
        return payload.mainNotes + payload.vaultNotes
    }

    public func exportMarkdownZip(includeVaultNotes: Bool, grant: VaultAccessGrant?) async throws -> Data {
        var exportedNotes = try await mainStore?.fetchNotes(includeTrashed: false) ?? []
        var vaultIncluded = false
        if includeVaultNotes, let grant, grant.isValid, let vaultStore {
            let vaultNotes = try await vaultStore.fetchDecryptedNotes(grant: grant)
            exportedNotes.append(contentsOf: vaultNotes)
            vaultIncluded = true
        }

        var entries: [(name: String, data: Data)] = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let metadata = MarkdownExportMetadata(
            appName: "AuPiDoX",
            exportedAt: Date(),
            noteCount: exportedNotes.count,
            includesVaultNotes: vaultIncluded
        )
        let metaData = try encoder.encode(metadata)
        entries.append((name: "metadata.json", data: metaData))

        for (index, note) in exportedNotes.enumerated() {
            let slug = Self.sanitizeFilename(note.title.isEmpty ? "note-\(index + 1)" : note.title)
            let filename = "\(slug)-\(note.id.uuidString.prefix(8)).md"
            let markdown = "# \(note.title)\n\n\(note.body)\n"
            entries.append((name: filename, data: Data(markdown.utf8)))
        }
        return PKZIPBuilder.build(entries: entries)
    }

    private func sealVaultBackupPayload(_ payload: BackupBundlePayload, passphrase: String) throws -> Data {
        let salt = try crypto.randomBytes(count: Self.saltByteCount)
        var passwordData = Data(passphrase.utf8)
        defer { MemoryZeroizer.zeroize(&passwordData) }
        var key = try crypto.pbkdf2SHA256(
            password: passwordData,
            salt: salt,
            iterations: iterations,
            keyByteCount: VaultCrypto.keyByteCount
        )
        defer { MemoryZeroizer.zeroize(&key) }

        var header = Data()
        header.append(Self.magic)
        header.append(Self.formatVersion)
        var bigEndianIter = UInt32(iterations).bigEndian
        header.append(Data(bytes: &bigEndianIter, count: 4))
        header.append(salt)

        var encoded = try JSONEncoder().encode(payload)
        defer { MemoryZeroizer.zeroize(&encoded) }
        let sealed = try crypto.seal(encoded, key: key, associatedData: header)

        var out = Data()
        out.append(header)
        out.append(sealed)
        return out
    }

    private func openVaultBackupPayload(_ archive: Data, passphrase: String) throws -> BackupBundlePayload {
        guard archive.count > Self.headerByteCount else {
            throw CoreStorageError.backupVerificationFailed
        }
        let header = Data(archive.prefix(Self.headerByteCount))
        let magicSlice = header.prefix(8)
        guard magicSlice == Self.magic || magicSlice == Self.legacyMagic else {
            throw CoreStorageError.backupVerificationFailed
        }
        guard header[8] == Self.formatVersion else {
            throw CoreStorageError.backupVerificationFailed
        }
        let iterVal = (UInt32(header[9]) << 24)
            | (UInt32(header[10]) << 16)
            | (UInt32(header[11]) << 8)
            | UInt32(header[12])
        let parsedIterations = Int(iterVal)
        guard parsedIterations >= 1_000 else {
            throw CoreStorageError.backupVerificationFailed
        }
        let salt = Data(header.suffix(Self.saltByteCount))
        let sealed = Data(archive.dropFirst(Self.headerByteCount))

        var passwordData = Data(passphrase.utf8)
        defer { MemoryZeroizer.zeroize(&passwordData) }
        var key = try crypto.pbkdf2SHA256(
            password: passwordData,
            salt: salt,
            iterations: parsedIterations,
            keyByteCount: VaultCrypto.keyByteCount
        )
        defer { MemoryZeroizer.zeroize(&key) }

        var plaintext = try crypto.open(sealed, key: key, associatedData: header)
        defer { MemoryZeroizer.zeroize(&plaintext) }
        return try JSONDecoder().decode(BackupBundlePayload.self, from: plaintext)
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "note" : String(collapsed.prefix(40))
    }
}

private enum PKZIPBuilder {
    static func build(entries: [(name: String, data: Data)]) -> Data {
        var archive = Data()
        var centralDirectory = Data()
        var offset: UInt32 = 0

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let nameLen = UInt16(nameData.count)

            var localHeader = Data()
            appendUInt32(0x04034b50, to: &localHeader)
            appendUInt16(20, to: &localHeader)
            appendUInt16(0, to: &localHeader)
            appendUInt16(0, to: &localHeader)
            appendUInt16(0, to: &localHeader)
            appendUInt16(0, to: &localHeader)
            appendUInt32(crc, to: &localHeader)
            appendUInt32(size, to: &localHeader)
            appendUInt32(size, to: &localHeader)
            appendUInt16(nameLen, to: &localHeader)
            appendUInt16(0, to: &localHeader)
            localHeader.append(nameData)
            localHeader.append(entry.data)

            var central = Data()
            appendUInt32(0x02014b50, to: &central)
            appendUInt16(20, to: &central)
            appendUInt16(20, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt32(crc, to: &central)
            appendUInt32(size, to: &central)
            appendUInt32(size, to: &central)
            appendUInt16(nameLen, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt16(0, to: &central)
            appendUInt32(0, to: &central)
            appendUInt32(offset, to: &central)
            central.append(nameData)

            offset &+= UInt32(localHeader.count)
            archive.append(localHeader)
            centralDirectory.append(central)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        let count = UInt16(entries.count)
        archive.append(centralDirectory)

        appendUInt32(0x06054b50, to: &archive)
        appendUInt16(0, to: &archive)
        appendUInt16(0, to: &archive)
        appendUInt16(count, to: &archive)
        appendUInt16(count, to: &archive)
        appendUInt32(cdSize, to: &archive)
        appendUInt32(cdOffset, to: &archive)
        appendUInt16(0, to: &archive)
        return archive
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        var littleEndian = value.littleEndian
        data.append(Data(bytes: &littleEndian, count: 2))
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var littleEndian = value.littleEndian
        data.append(Data(bytes: &littleEndian, count: 4))
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = (crc & 1) == 1 ? UInt32(0xEDB8_8320) : 0
                crc = (crc >> 1) ^ mask
            }
        }
        return ~crc
    }
}
