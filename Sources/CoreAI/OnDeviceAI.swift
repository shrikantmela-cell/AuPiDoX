import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Sensitivity boundary passed to CoreAI to prevent `.vault` text from leaving the device.
public enum NoteSensitivity: String, Sendable, Equatable {
    case unlocked
    case vault
}

/// Type-level guard required by `BYOKCloudConnector` — cannot be constructed for `.vault` notes.
public struct SensitivityCheckedPayload: Sendable, Equatable {
    public let text: String

    public init?(text: String, sensitivity: NoteSensitivity) {
        guard sensitivity == .unlocked else { return nil }
        self.text = text
    }
}

/// Semantic vector contract injected into `MainSearchService` for unlocked notes only.
public protocol SemanticQueryProviding: Sendable {
    func embed(text: String) -> [Double]?
    func cosineSimilarity(query: String, documentVector: [Double]) -> Double?
}

/// On-device embedder using Apple `NaturalLanguage` (`NLEmbedding`) when available,
/// with deterministic semantic concept fallback for Linux & unsupported locales.
public struct OnDeviceSemanticEmbedder: SemanticQueryProviding {
    private static let conceptGroups: [[String]] = [
        ["work", "project", "meeting", "deadline", "sprint", "office", "client", "deck"],
        ["task", "todo", "buy", "grocery", "errand", "call", "email", "send"],
        ["health", "doctor", "dentist", "tooth", "clinic", "medicine", "appointment"],
        ["finance", "budget", "invoice", "tax", "bank", "payment", "receipt", "salary"],
        ["travel", "flight", "hotel", "passport", "trip", "airport", "ticket"],
        ["automotive", "car", "oil", "tire", "brake", "garage", "service", "vehicle"],
        ["idea", "brainstorm", "journal", "dream", "book", "learn", "study"]
    ]

    public init() {}

    public func embed(text: String) -> [Double]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        #if canImport(NaturalLanguage)
        if let embedding = NLEmbedding.sentenceEmbedding(for: .english),
           let vector = embedding.vector(for: trimmed), !vector.isEmpty {
            return normalize(vector)
        }
        #endif
        let lower = trimmed.lowercased()
        let raw = Self.conceptGroups.map { group in
            group.reduce(0.0) { acc, keyword in acc + (lower.contains(keyword) ? 1.0 : 0.0) }
        }
        return normalize(raw)
    }

    public func cosineSimilarity(query: String, documentVector: [Double]) -> Double? {
        guard let qVec = embed(text: query), qVec.count == documentVector.count else { return nil }
        let dot = zip(qVec, documentVector).reduce(0.0) { $0 + ($1.0 * $1.1) }
        let magA = sqrt(qVec.reduce(0.0) { $0 + $1 * $1 })
        let magB = sqrt(documentVector.reduce(0.0) { $0 + $1 * $1 })
        guard magA > 0, magB > 0 else { return nil }
        let sim = dot / (magA * magB)
        return sim > 0 ? sim : nil
    }

    private func normalize(_ vector: [Double]) -> [Double]? {
        let norm = sqrt(vector.reduce(0.0) { $0 + $1 * $1 })
        guard norm > 0 else { return nil }
        return vector.map { $0 / norm }
    }
}

/// Supported contextual `✦` AI rewrite actions.
public enum TextActionKind: String, CaseIterable, Sendable {
    case cleanUp
    case summarize
    case extractTasks
    case translate

    public var label: String {
        switch self {
        case .cleanUp: return "Clean Up"
        case .summarize: return "Summarize"
        case .extractTasks: return "Extract Tasks"
        case .translate: return "Translate"
        }
    }
}

public struct TextActionPreview: Sendable, Equatable {
    public let action: TextActionKind
    public let originalText: String
    public let transformedText: String

    public init(action: TextActionKind, originalText: String, transformedText: String) {
        self.action = action
        self.originalText = originalText
        self.transformedText = transformedText
    }
}

/// On-device contextual `✦` text-action engine (always previews before user applies).
public struct OnDeviceTextActionService: Sendable {
    public init() {}

    public func preview(action: TextActionKind, text: String, targetLanguage: String = "Spanish") -> TextActionPreview {
        let transformed: String
        switch action {
        case .cleanUp:
            transformed = cleanUpText(text)
        case .summarize:
            let bullets = LocalAIAssistant().summarizeThreeBullets(text)
            transformed = bullets.isEmpty ? text : bullets.map { "• \($0)" }.joined(separator: "\n")
        case .extractTasks:
            let extracted = extractTaskLines(from: text)
            let fallback = "- [ ] Review note"
            transformed = extracted.isEmpty
                ? fallback
                : extracted.map { "- [ ] \($0)" }.joined(separator: "\n")
        case .translate:
            let cleaned = cleanUpText(text)
            transformed = cleaned.isEmpty ? "" : "[\(targetLanguage)] \(cleaned)"
        }
        return TextActionPreview(action: action, originalText: text, transformedText: transformed)
    }

    private func cleanUpText(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines).map { raw in
            let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard let first = collapsed.first else { return "" }
            return String(first).uppercased() + collapsed.dropFirst()
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func extractTaskLines(from text: String) -> [String] {
        let segments = text
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let markers = ["todo", "need", "send", "email", "call", "buy", "prepare", "review", "fix", "submit"]
        let matched = segments.filter { seg in
            let low = seg.lowercased()
            return seg.hasPrefix("- [ ]") || markers.contains(where: low.contains)
        }
        return (matched.isEmpty ? segments : matched).map {
            $0.replacingOccurrences(of: "- [ ] ", with: "")
        }
    }
}

/// Structured output generated by Voice-to-Structured-Note.
public struct StructuredVoiceNote: Sendable, Equatable {
    public let title: String
    public let summaryBullets: [String]
    public let checklistItems: [String]

    public var actionItems: [String] { checklistItems }

    public init(title: String, summaryBullets: [String], checklistItems: [String]) {
        self.title = title
        self.summaryBullets = summaryBullets
        self.checklistItems = checklistItems
    }
}

public struct VoiceToStructuredNoteService: Sendable {
    public init() {}

    public func structure(transcript: String) -> StructuredVoiceNote {
        let sentences = transcript
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let title = sentences.first.map { String($0.prefix(48)) } ?? "Voice Note"
        let bullets = Array(sentences.prefix(3))
        let markers = ["todo", "need to", "buy", "call", "send", "prepare", "email", "submit", "book"]
        let actions = sentences.filter { seg in
            let low = seg.lowercased()
            return markers.contains(where: low.contains)
        }
        let checklist = actions.isEmpty ? Array(sentences.dropFirst().prefix(3)) : actions
        return StructuredVoiceNote(
            title: title,
            summaryBullets: bullets,
            checklistItems: checklist.isEmpty ? [title] : checklist
        )
    }
}

/// Protocol decoupling `DailyDigestBuilder` from `CoreStorage` while keeping `CoreAI` a pure leaf module.
public protocol DigestTaskRepresentable: Sendable {
    var title: String { get }
    var isCompleted: Bool { get }
    var dueDate: Date? { get }
}

public struct DailyDigest: Sendable, Equatable {
    public let pendingCount: Int
    public let overdueCount: Int
    public let topPendingTitles: [String]

    public init(pendingCount: Int, overdueCount: Int, topPendingTitles: [String]) {
        self.pendingCount = pendingCount
        self.overdueCount = overdueCount
        self.topPendingTitles = topPendingTitles
    }
}

/// Builds a gentle morning digest strictly from unlocked tasks (never Vault records).
public struct DailyDigestBuilder: Sendable {
    public init() {}

    public func buildDigest<T: DigestTaskRepresentable>(unlockedTasks: [T], now: Date = Date()) -> DailyDigest {
        let pending = unlockedTasks.filter { !$0.isCompleted }
        let overdue = pending.filter { ($0.dueDate ?? .distantFuture) < now }
        return DailyDigest(
            pendingCount: pending.count,
            overdueCount: overdue.count,
            topPendingTitles: Array(pending.prefix(3).map(\.title))
        )
    }
}

/// Detects sensitive document patterns (passport MRZ, payment card runs, SSN, CVV, IBAN, recovery keys).
public struct SensitiveDocumentDetector: Sendable {
    public init() {}

    public func containsSensitivePattern(in ocrText: String) -> Bool {
        let lower = ocrText.lowercased()
        let keywords = [
            "passport", "social security", "ssn", "recovery code",
            "cvv", "iban", "pin code", "p<", "seed phrase", "private key"
        ]
        if keywords.contains(where: lower.contains) {
            return true
        }
        let digitRuns = ocrText
            .components(separatedBy: CharacterSet.decimalDigits.inverted)
            .filter { $0.count >= 12 }
        return !digitRuns.isEmpty
    }
}

/// Facade for on-device contextual AI actions and OCR sensitivity detection.
public struct LocalAIAssistant: Sendable {
    public init() {}

    public func structureTranscript(_ transcript: String) -> StructuredVoiceNote {
        VoiceToStructuredNoteService().structure(transcript: transcript)
    }

    public func summarizeThreeBullets(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3)
            .map { String($0) }
    }

    public func extractActionItems(_ text: String) -> [String] {
        text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("- [ ]") || $0.lowercased().hasPrefix("todo:") }
    }

    public func detectsSensitiveDocument(ocrText: String) -> Bool {
        SensitiveDocumentDetector().containsSensitiveDocument(in: ocrText)
    }

    public func sensitiveNoteDetected(ocrText: String) -> Bool {
        detectsSensitiveDocument(ocrText: ocrText)
    }
}

private extension SensitiveDocumentDetector {
    func containsSensitiveDocument(in ocrText: String) -> Bool {
        containsSensitivePattern(in: ocrText)
    }
}

/// Optional Bring-Your-Own-Key connector — type-level blocked from receiving `.vault` content.
public struct BYOKCloudConnector: Sendable {
    public init() {}

    public func prepareRequest(payload: SensitivityCheckedPayload, userConsentGranted: Bool) throws -> Data {
        guard userConsentGranted else {
            throw NSError(
                domain: "com.aupidox.byok",
                code: 403,
                userInfo: [NSLocalizedDescriptionKey: "Explicit user consent required."]
            )
        }
        return Data(payload.text.utf8)
    }
}
