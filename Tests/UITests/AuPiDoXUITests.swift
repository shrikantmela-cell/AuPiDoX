import XCTest

@MainActor
final class AuPiDoXUITests: XCTestCase {
    func testLaunchAndCoreHomeVaultSettingsPaywallAccessibilityJourneys() throws {
        #if os(iOS)
        let app = XCUIApplication()
        app.launch()

        // Onboarding -> Skip to Home
        let skipOnboarding = app.buttons["Skip Onboarding"]
        if skipOnboarding.waitForExistence(timeout: 5) {
            skipOnboarding.tap()
        }

        // Home workspace controls, + button, Folder, Main Search, Tasks & Accessibility
        let newNoteButton = app.buttons["New Note"]
        XCTAssertTrue(newNoteButton.waitForExistence(timeout: 10), "Home + button must exist")
        XCTAssertTrue(app.buttons["Secret Vault"].exists)
        XCTAssertTrue(app.buttons["Settings"].exists)
        XCTAssertTrue(app.buttons["Toggle Grid or List"].exists)
        XCTAssertTrue(app.buttons["Folder All"].exists)

        let mainSearchField = app.searchFields.firstMatch
        if mainSearchField.exists {
            mainSearchField.tap()
            mainSearchField.typeText("Main Search")
        }

        // Editor journey: +, checklist, In-Note Find, and AI actions
        newNoteButton.tap()
        let findButton = app.buttons["Find in Note"]
        XCTAssertTrue(findButton.waitForExistence(timeout: 5), "In-Note Find button must exist")
        findButton.tap()
        let inNoteFindField = app.textFields["In-Note Find Query"]
        XCTAssertTrue(inNoteFindField.exists)

        let checklistButton = app.buttons["Insert Checklist"]
        if checklistButton.exists {
            checklistButton.tap()
        }
        let aiButton = app.buttons["On-Device AI Actions"]
        if aiButton.exists {
            aiButton.tap()
            if app.buttons["Cancel"].waitForExistence(timeout: 2) {
                app.buttons["Cancel"].tap()
            }
        }
        XCTAssertTrue(app.buttons["Save Note"].exists)
        app.buttons["Save Note"].tap()

        // Tasks tab journey
        let segment = app.segmentedControls["homeSegmentPicker"]
        if segment.exists {
            segment.buttons["Tasks"].tap()
        }

        // Vault journey
        app.buttons["Secret Vault"].tap()
        XCTAssertTrue(app.navigationBars["Secret Vault"].waitForExistence(timeout: 5))
        app.swipeDown()

        // Settings & Paywall journey
        if app.buttons["Settings"].waitForExistence(timeout: 5) {
            app.buttons["Settings"].tap()
            let paywallLink = app.buttons["Open AuPiDoX Pro Paywall"]
            if paywallLink.waitForExistence(timeout: 5) {
                paywallLink.tap()
                XCTAssertTrue(app.buttons["Restore Purchases"].waitForExistence(timeout: 5))
            }
        }
        #endif
    }
}
