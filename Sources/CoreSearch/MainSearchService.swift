import CoreAI
import CoreStorage
import Foundation

/// Main Search Service for UNLOCKED notes ONLY.
///
/// Security guarantee: accepts ONLY `MainSearchableStore` and holds zero references
/// to any Vault store, ciphertext, or access grant.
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

        if let semanticProvider, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let candidates = try await store.fetchSemanticCandidates()
            for candidate in candidates {
                if let sim = semanticProvider.cosineSimilarity(query: query, documentVector: candidate.vector),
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

        return combined.values
            .sorted { $0.score == $1.score ? $0.updatedAt > $1.updatedAt : $0.score > $1.score }
            .prefix(max(limit, 0))
            .map { $0 }
    }
}
