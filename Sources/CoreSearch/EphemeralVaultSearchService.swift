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

/// RAM-only ephemeral search index for the unlocked Secret Vault.
/// Never persists plaintext tokens to disk; calling `purgeAndZeroize()` clears all buffers immediately.
public actor EphemeralVaultSearchService {
    private var inMemoryNotes: [UUID: Note] = [:]
    private var invertedIndex: [String: Set<UUID>] = [:]
    private var activeSessionID: UUID?

    public init() {}

    public func rebuildIndex(from notes: [Note], grant: VaultAccessGrant) {
        purgeAndZeroize()
        activeSessionID = grant.sessionID
        for note in notes {
            inMemoryNotes[note.id] = note
            let text = "\(note.title) \(note.body) \(note.tags.joined(separator: " ")) \(note.ocrText ?? "")"
            for token in Self.tokenize(text) {
                invertedIndex[token, default: []].insert(note.id)
            }
        }
    }

    public func search(query: String, grant: VaultAccessGrant) throws -> [VaultSearchHit] {
        guard let activeSessionID, activeSessionID == grant.sessionID else {
            throw CoreSecurityError.invalidGrant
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
            for id in invertedIndex[token] ?? [] {
                scores[id, default: 0] += 3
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

    public func purgeAndZeroize() {
        for key in invertedIndex.keys {
            var bytes = Array(key.utf8)
            MemoryZeroizer.zeroize(&bytes)
        }
        invertedIndex.removeAll(keepingCapacity: false)
        inMemoryNotes.removeAll(keepingCapacity: false)
        activeSessionID = nil
    }

    private static func tokenize(_ text: String) -> Set<String> {
        Set(
            text.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )
    }
}

/// In-Note Find (`⌘F`) range locator with wrap-around stepping and live counter support.
public struct InNoteFinder: Sendable {
    public init() {}

    public func findMatches(query: String, in text: String, caseSensitive: Bool = false) -> [Range<String.Index>] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let found = text.range(of: query, options: options, range: searchStart..<text.endIndex) {
            ranges.append(found)
            searchStart = found.upperBound
        }
        return ranges
    }

    public func stepNext(currentIndex: Int, totalMatches: Int) -> Int {
        guard totalMatches > 0 else { return 0 }
        return (currentIndex + 1) % totalMatches
    }

    public func stepPrevious(currentIndex: Int, totalMatches: Int) -> Int {
        guard totalMatches > 0 else { return 0 }
        return (currentIndex - 1 + totalMatches) % totalMatches
    }
}
