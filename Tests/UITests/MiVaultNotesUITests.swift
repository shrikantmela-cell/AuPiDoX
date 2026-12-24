import XCTest

final class MiVaultNotesUITests: XCTestCase {
    func testLaunchShowsHomeControls() throws {
        #if os(iOS)
        let app = XCUIApplication()
        app.launch()
        let newNoteButton = app.buttons["New Note"]
        XCTAssertTrue(newNoteButton.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Settings"].exists)
        XCTAssertTrue(app.buttons["Secret Vault"].exists)
        XCTAssertTrue(app.buttons["Toggle Grid or List"].exists)
        #endif
    }
}
