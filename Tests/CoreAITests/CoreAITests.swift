import CoreAI
import XCTest

final class CoreAITests: XCTestCase {
    func testSensitivityGuardBlocksVaultFromBYOK() {
        XCTAssertNil(SensitivityCheckedPayload(text: "secret", sensitivity: .vault))
        XCTAssertNotNil(SensitivityCheckedPayload(text: "public note", sensitivity: .unlocked))
    }

    func testVoiceStructuringAndSensitiveDocDetection() {
        let ai = LocalAIAssistant()
        let structured = ai.structureTranscript("Team sync. We need to ship release Friday. Call Alex tomorrow.")
        XCTAssertEqual(structured.title, "Team sync")
        XCTAssertFalse(structured.actionItems.isEmpty)
        XCTAssertTrue(ai.detectsSensitiveDocument(ocrText: "Passport Number 123456789012"))
        XCTAssertFalse(ai.detectsSensitiveDocument(ocrText: "Pick up apples and bread"))
    }
}
