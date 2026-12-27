import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@_exported import SwiftE2ESecuritySupport
import CoreSecurity
import CoreStorage
import CoreSearch
import CoreAI
import CoreMonetization

/// Opaque-box Sendable semantic embedding double conforming strictly to CoreAI.SemanticQueryProviding.
public struct OpaqueMockSemanticProvider: SemanticQueryProviding, Sendable {
    public init() {}

    public func embed(text: String) -> [Double]? {
        let lower = text.lowercased()
        if lower.contains("automotive") || lower.contains("car") || lower.contains("tire") || lower.contains("oil") {
            return [0.95, 0.10, 0.05]
        }
        if lower.contains("dentist") || lower.contains("tooth") || lower.contains("doctor") {
            return [0.10, 0.95, 0.05]
        }
        if lower.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        return [0.05, 0.05, 0.95]
    }

    public func cosineSimilarity(query: String, documentVector: [Double]) -> Double? {
        guard let qv = embed(text: query), qv.count == documentVector.count else {
            return nil
        }
        let dot = zip(qv, documentVector).reduce(0.0) { $0 + ($1.0 * $1.1) }
        let magA = sqrt(qv.reduce(0.0) { $0 + $1 * $1 })
        let magB = sqrt(documentVector.reduce(0.0) { $0 + $1 * $1 })
        guard magA > 0, magB > 0 else { return nil }
        return dot / (magA * magB)
    }
}
