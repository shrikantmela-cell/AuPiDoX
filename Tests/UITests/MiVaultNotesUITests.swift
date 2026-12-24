import XCTest

final class MiVaultNotesUITests: XCTestCase {
    func testLaunchShowsHomeControls() throws {
        #if os(iOS)
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["New Note"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Settings"].exists)
        #endif
    }
}
