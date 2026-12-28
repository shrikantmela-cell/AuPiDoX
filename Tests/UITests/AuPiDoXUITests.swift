import XCTest

@MainActor
final class AuPiDoXUITests: XCTestCase {
    func testLaunchAndCoreHomeVaultSettingsPaywallAccessibilityJourneys() throws {
        #if os(iOS)
        let app = XCUIApplication()
        app.launch()

        let skipOnboarding = app.buttons["Skip Onboarding"]
        if skipOnboarding.waitForExistence(timeout: 5) {
            skipOnboarding.tap()
        }

        runHomeAndEditorJourney(in: app)
        runVaultJourney(in: app)
        runSettingsAndPaywallJourney(in: app)
        #endif
    }

    #if os(iOS)
    private func runHomeAndEditorJourney(in app: XCUIApplication) {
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

        newNoteButton.tap()
        let findButton = app.buttons["Find in Note"]
        XCTAssertTrue(findButton.waitForExistence(timeout: 5), "In-Note Find button must exist")
        findButton.tap()
        XCTAssertTrue(app.textFields["In-Note Find Query"].exists)

        let checklistButton = app.buttons["Insert Checklist"]
        if checklistButton.exists { checklistButton.tap() }
        let aiButton = app.buttons["On-Device AI Actions"]
        if aiButton.exists {
            aiButton.tap()
            if app.buttons["Cancel"].waitForExistence(timeout: 2) { app.buttons["Cancel"].tap() }
        }
        XCTAssertTrue(app.buttons["Save Note"].exists)
        app.buttons["Save Note"].tap()

        let segment = app.segmentedControls["homeSegmentPicker"]
        if segment.exists { segment.buttons["Tasks"].tap() }
    }

    private func runVaultJourney(in app: XCUIApplication) {
        app.buttons["Secret Vault"].tap()
        XCTAssertTrue(app.navigationBars["Secret Vault"].waitForExistence(timeout: 5))
        let closeVault = app.buttons["Close Secret Vault"]
        if closeVault.waitForExistence(timeout: 3) {
            closeVault.tap()
        } else {
            app.swipeDown()
        }
    }

    private func runSettingsAndPaywallJourney(in app: XCUIApplication) {
        let settingsButton = app.buttons["Settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5))
        settingsButton.tap()
        let paywallLink = app.buttons["Open AuPiDoX Pro Paywall"]
        if !paywallLink.waitForExistence(timeout: 3) { app.swipeUp() }
        if paywallLink.waitForExistence(timeout: 5) {
            if !paywallLink.isHittable { app.swipeUp() }
            paywallLink.tap()
            let restoreButton = app.buttons["Restore Purchases"]
            if !restoreButton.waitForExistence(timeout: 3) { app.swipeUp() }
            XCTAssertTrue(restoreButton.waitForExistence(timeout: 5))
        }
    }
    #endif
}
