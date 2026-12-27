import Foundation
import XCTest
@testable import CoreSecurity

final class ClipboardGuardTests: XCTestCase {
    func testCopySensitiveExpiresAfter30Seconds() {
        let clock = MutableTestClock()
        let pasteboard = InMemoryPasteboard()
        let guardObj = ClipboardGuard(pasteboard: pasteboard, now: clock.now)

        guardObj.copySensitive("vault-secret-token", expiresAfter: 30)
        XCTAssertEqual(pasteboard.string, "vault-secret-token")

        clock.advance(by: 29)
        XCTAssertFalse(guardObj.clearIfExpired())
        XCTAssertEqual(pasteboard.string, "vault-secret-token")

        clock.advance(by: 1)
        XCTAssertTrue(guardObj.clearIfExpired())
        XCTAssertNil(pasteboard.string)
    }

    func testClipboardPreservesNewUserCopyWhenChangeCountAdvances() {
        let clock = MutableTestClock()
        let pasteboard = InMemoryPasteboard()
        let guardObj = ClipboardGuard(pasteboard: pasteboard, now: clock.now)

        guardObj.copySensitive("vault-secret", expiresAfter: 30)
        XCTAssertEqual(pasteboard.string, "vault-secret")

        // Simulate user copying something else outside the vault
        pasteboard.string = "public-note-text"

        clock.advance(by: 35)
        XCTAssertFalse(guardObj.clearIfExpired())
        XCTAssertEqual(pasteboard.string, "public-note-text")
    }

    func testSupersedingCopyAndManualClear() {
        let clock = MutableTestClock()
        let pasteboard = InMemoryPasteboard()
        let guardObj = ClipboardGuard(pasteboard: pasteboard, now: clock.now)

        guardObj.copySensitive("first-secret", expiresAfter: 30)
        clock.advance(by: 20)
        guardObj.copySensitive("second-secret", expiresAfter: 30)

        // At t=35 (15s after second copy), second secret must still remain
        clock.advance(by: 15)
        XCTAssertFalse(guardObj.clearIfExpired())
        XCTAssertEqual(pasteboard.string, "second-secret")

        XCTAssertTrue(guardObj.clearNowIfUnchanged())
        XCTAssertNil(pasteboard.string)
    }

    func testAsyncExpirationTimerWipesPasteboard() async throws {
        let pasteboard = InMemoryPasteboard()
        let guardObj = ClipboardGuard(pasteboard: pasteboard)

        guardObj.copySensitive("ephemeral-otp", expiresAfter: 0.05)
        XCTAssertEqual(pasteboard.string, "ephemeral-otp")

        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertNil(pasteboard.string)
    }

    func testCopySensitiveEmptyStringIsNoOpAndPreservesPasteboard() {
        let clock = MutableTestClock()
        let pasteboard = InMemoryPasteboard()
        let guardObj = ClipboardGuard(pasteboard: pasteboard, now: clock.now)

        guardObj.copySensitive("", expiresAfter: 30)
        XCTAssertNil(pasteboard.string)
        XCTAssertEqual(pasteboard.changeCount, 0)
        XCTAssertNil(pasteboard.lastExpirationDate)
        XCTAssertFalse(guardObj.clearIfExpired())

        pasteboard.string = "keep-user-text"
        let countBefore = pasteboard.changeCount

        guardObj.copySensitive("", expiresAfter: 30)
        XCTAssertEqual(pasteboard.string, "keep-user-text")
        XCTAssertEqual(pasteboard.changeCount, countBefore)
        XCTAssertNil(pasteboard.lastExpirationDate)

        clock.advance(by: 35)
        XCTAssertFalse(guardObj.clearIfExpired())
        XCTAssertFalse(guardObj.clearNowIfUnchanged())
        XCTAssertEqual(pasteboard.string, "keep-user-text")
    }

    func testCopySensitiveEmptyStringPreservesPendingSensitiveExpiration() {
        let clock = MutableTestClock()
        let pasteboard = InMemoryPasteboard()
        let guardObj = ClipboardGuard(pasteboard: pasteboard, now: clock.now)

        guardObj.copySensitive("pending-secret", expiresAfter: 30)
        let countAfterSecret = pasteboard.changeCount
        let expectedExpiry = clock.now().addingTimeInterval(30)

        clock.advance(by: 10)
        guardObj.copySensitive("", expiresAfter: 5)

        XCTAssertEqual(pasteboard.string, "pending-secret")
        XCTAssertEqual(pasteboard.changeCount, countAfterSecret)
        XCTAssertEqual(pasteboard.lastExpirationDate, expectedExpiry)

        clock.advance(by: 19)
        XCTAssertFalse(guardObj.clearIfExpired())
        XCTAssertEqual(pasteboard.string, "pending-secret")

        clock.advance(by: 1)
        XCTAssertTrue(guardObj.clearIfExpired())
        XCTAssertNil(pasteboard.string)
    }

    func testAsyncEmptyCopyDoesNotCancelPendingExpirationTimer() async throws {
        let pasteboard = InMemoryPasteboard()
        let guardObj = ClipboardGuard(pasteboard: pasteboard)

        guardObj.copySensitive("async-secret", expiresAfter: 0.05)
        guardObj.copySensitive("", expiresAfter: 30)
        XCTAssertEqual(pasteboard.string, "async-secret")

        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertNil(pasteboard.string)
    }
}
