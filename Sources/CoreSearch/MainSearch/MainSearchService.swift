import CoreAI
import CoreStorage
import Foundation

/// Main Search Service for UNLOCKED notes ONLY.
///
/// Security guarantee: accepts ONLY `MainSearchableStore` and holds zero references
/// to any protected store, ciphertext, or access capability.
public final class MainSearchService: Sendable {
    private let store: any MainSearchableStore
    private let semanticProvider: (any SemanticQueryProviding)?

    public init(
        store: any MainSearchableStore,
        semanticProvider: (any SemanticQueryProviding)? = nil
    ) {
        self.store = store
        self.semanticProvider = semanticProvider
    }

    public func search(query: String, limit: Int = 50) async throws -> [MainSearchHit] {
        var combined: [UUID: MainSearchHit] = [:]
        for hit in try await store.searchFTS(query: query, limit: limit) {
            combined[hit.id] = hit
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let semanticProvider, !trimmed.isEmpty {
            let nullBaseline = semanticProvider.embed(text: "__aupidox_oov_baseline_probe__")
            let queryVec = semanticProvider.embed(text: trimmed)
            let isQueryOOV = (nullBaseline != nil && queryVec == nullBaseline)
            if !isQueryOOV {
                let candidates = try await store.fetchSemanticCandidates()
                for candidate in candidates {
                    let docVec = candidate.vector.isEmpty
                        ? (semanticProvider.embed(text: "\(candidate.title) \(candidate.snippet)") ?? [])
                        : candidate.vector
                    if candidate.vector.isEmpty, let nullBaseline, docVec == nullBaseline {
                        continue
                    }
                    if let sim = semanticProvider.cosineSimilarity(query: trimmed, documentVector: docVec),
                       sim > 0.25 {
                        let boost = sim * 2.0
                        if let existing = combined[candidate.noteID] {
                            combined[candidate.noteID] = MainSearchHit(
                                id: existing.id,
                                title: existing.title,
                                snippet: existing.snippet,
                                score: existing.score + boost,
                                updatedAt: existing.updatedAt
                            )
                        } else {
                            combined[candidate.noteID] = MainSearchHit(
                                id: candidate.noteID,
                                title: candidate.title,
                                snippet: candidate.snippet,
                                score: boost,
                                updatedAt: candidate.updatedAt
                            )
                        }
                    }
                }
            }
        }

        return combined.values
            .sorted { $0.score == $1.score ? $0.updatedAt > $1.updatedAt : $0.score > $1.score }
            .prefix(max(limit, 0))
            .map { $0 }
    }

    public func wikiLinkSuggestions(prefix: String, limit: Int = 8) async throws -> [MainSearchHit] {
        let hits = try await search(query: prefix, limit: limit)
        let lower = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return hits }
        return hits.filter { $0.title.lowercased().contains(lower) }
    }

    public func resolveWikiLink(title: String) async throws -> MainSearchHit? {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        let hits = try await search(query: title, limit: 25)
        return hits.first { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower }
    }
}
