import CoreAI
import Foundation
import XCTest

final class CoreAITests: XCTestCase {
    func testSensitivityGuardBlocksVaultFromBYOK() {
        XCTAssertNil(SensitivityCheckedPayload(text: "Vault Secret", sensitivity: .vault))
        let allowed = SensitivityCheckedPayload(text: "Public Note", sensitivity: .unlocked)
        XCTAssertNotNil(allowed)
        if let allowed {
            let connector = BYOKCloudConnector()
            XCTAssertThrowsError(try connector.prepareRequest(payload: allowed, userConsentGranted: false))
            XCTAssertNoThrow(try connector.prepareRequest(payload: allowed, userConsentGranted: true))
        }
    }

    func testVoiceStructuringTextActionsAndSensitiveDocDetection() {
        let assistant = LocalAIAssistant()
        let structured = assistant.structureTranscript("Sprint kickoff today. Need to send slides. Call supplier.")
        XCTAssertFalse(structured.title.isEmpty)
        XCTAssertFalse(structured.summaryBullets.isEmpty)
        XCTAssertFalse(structured.checklistItems.isEmpty)

        let textService = OnDeviceTextActionService()
        for kind in TextActionKind.allCases {
            let preview = textService.preview(action: kind, text: "draft notes. send deck tomorrow")
            XCTAssertFalse(preview.transformedText.isEmpty)
        }

        XCTAssertTrue(assistant.detectsSensitiveDocument(ocrText: "Passport P<IND123456789012"))
        XCTAssertFalse(assistant.detectsSensitiveDocument(ocrText: "Buy bananas and coffee"))
    }

    func testSemanticEmbedderSimilarityAndDailyDigest() {
        let embedder = OnDeviceSemanticEmbedder()
        let docVec = embedder.embed(text: "Automotive oil change and tire rotation")
        XCTAssertNotNil(docVec)
        if let docVec {
            let sim = embedder.cosineSimilarity(query: "car oil service", documentVector: docVec)
            XCTAssertNotNil(sim)
            XCTAssertGreaterThan(sim ?? 0, 0.5)
        }

        struct MockTask: DigestTaskRepresentable {
            let title: String
            let isCompleted: Bool
            let dueDate: Date?
        }

        let digest = DailyDigestBuilder().buildDigest(unlockedTasks: [
            MockTask(title: "Submit invoice", isCompleted: false, dueDate: Date().addingTimeInterval(-600)),
            MockTask(title: "Done item", isCompleted: true, dueDate: nil)
        ])
        XCTAssertEqual(digest.pendingCount, 1)
        XCTAssertEqual(digest.overdueCount, 1)
    }
}
