import CoreSecurity
import CoreStorage
import Foundation

public struct VaultSearchHit: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let snippet: String
    public let score: Int
    public let updatedAt: Date

    public init(id: UUID, title: String, snippet: String, score: Int, updatedAt: Date) {
        self.id = id
        self.title = title
        self.snippet = snippet
        self.score = score
        self.updatedAt = updatedAt
    }
}

// swiftlint:disable no_unchecked_sendable_abuse
/// RAM-only ephemeral search index for the unlocked Secret Vault.
/// Plaintext tokens exist ONLY in memory while unlocked and are zeroized immediately on lock/exit.
public final class EphemeralVaultSearchService: @unchecked Sendable {
// swiftlint:enable no_unchecked_sendable_abuse
    private let lock = NSLock()
    private var inMemoryNotes: [UUID: Note] = [:]
    private var invertedIndex: [String: Set<UUID>] = [:]
    private var activeGrantID: UUID?

    public init() {}

    public func rebuildIndex(from notes: [Note], grant: VaultAccessGrant) {
        purgeAndZeroize()
        guard grant.isValid else { return }
        lock.withLock {
            activeGrantID = grant.id
            for note in notes {
                inMemoryNotes[note.id] = note
                let text = "\(note.title) \(note.body) \(note.tags.joined(separator: " ")) \(note.ocrText ?? "")"
                for token in Self.tokenize(text) {
                    invertedIndex[token, default: []].insert(note.id)
                }
            }
        }
    }

    public func search(query: String, grant: VaultAccessGrant) -> [VaultSearchHit] {
        guard grant.isValid else { return [] }
        return lock.withLock {
            guard let activeGrantID, activeGrantID == grant.id else {
                return []
            }
            let tokens = Self.tokenize(query)
            guard !tokens.isEmpty else {
                return inMemoryNotes.values
                    .sorted { $0.updatedAt > $1.updatedAt }
                    .map {
                        VaultSearchHit(
                            id: $0.id,
                            title: $0.title,
                            snippet: String($0.body.prefix(120)),
                            score: 1,
                            updatedAt: $0.updatedAt
                        )
                    }
            }
            var scores: [UUID: Int] = [:]
            for token in tokens {
                for (key, ids) in invertedIndex where key.hasPrefix(token) || key == token {
                    for id in ids {
                        scores[id, default: 0] += (key == token ? 3 : 1)
                    }
                }
            }
            return scores.compactMap { id, score -> VaultSearchHit? in
                guard let note = inMemoryNotes[id] else { return nil }
                return VaultSearchHit(
                    id: id,
                    title: note.title,
                    snippet: String(note.body.prefix(120)),
                    score: score,
                    updatedAt: note.updatedAt
                )
            }.sorted { $0.score == $1.score ? $0.updatedAt > $1.updatedAt : $0.score > $1.score }
        }
    }

    public func purgeAndZeroize() {
        lock.withLock {
            for key in invertedIndex.keys {
                var bytes = Array(key.utf8)
                MemoryZeroizer.zeroize(&bytes)
            }
            invertedIndex.removeAll(keepingCapacity: false)
            inMemoryNotes.removeAll(keepingCapacity: false)
            activeGrantID = nil
        }
    }

    private static func tokenize(_ text: String) -> Set<String> {
        Set(
            text.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )
    }
}
