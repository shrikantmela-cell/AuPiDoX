import CoreAI
import XCTest

final class CoreAITests: XCTestCase {
    func testSensitivityGuardBlocksVaultFromBYOK() {
        XCTAssertNil(SensitivityCheckedPayload(text: "secret", sensitivity: .vault))
        XCTAssertNotNil(SensitivityCheckedPayload(text: "public note", sensitivity: .unlocked))
    }

    func testVoiceStructuringAndSensitiveDocDetection() {
        let assistant = LocalAIAssistant()
        let structured = assistant.structureTranscript("Team sync. We need to ship release Friday. Call Alex tomorrow.")
        XCTAssertEqual(structured.title, "Team sync")
        XCTAssertFalse(structured.actionItems.isEmpty)
        XCTAssertTrue(assistant.detectsSensitiveDocument(ocrText: "Passport Number 123456789012"))
        XCTAssertFalse(assistant.detectsSensitiveDocument(ocrText: "Pick up apples and bread"))
    }
}
