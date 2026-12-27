import CoreMonetization
import XCTest

final class CoreMonetizationTests: XCTestCase {
    func testFreeForeverCoreAndProGating() async {
        let manager = StoreKitManager()
        let initial = await manager.currentEntitlement
        XCTAssertFalse(initial.isPro)

        let policy = FeatureGatePolicy()
        XCTAssertTrue(policy.canUseCoreNotesAndVault(entitlement: .free))
        XCTAssertTrue(policy.isAllowed(.localNotesAndTasks, entitlement: .free))
        XCTAssertTrue(policy.isAllowed(.secretVaultAndSearch, entitlement: .free))
        XCTAssertTrue(policy.isAllowed(.inNoteFind, entitlement: .free))
        XCTAssertTrue(policy.isAllowed(.markdownAndBackupExport, entitlement: .free))
        XCTAssertFalse(policy.canUseProCloudSync(entitlement: .free))

        let upgraded = await manager.applyVerifiedEntitlements([AuPiDoXProductID.proAnnual.rawValue])
        XCTAssertTrue(upgraded.isPro)
        XCTAssertTrue(policy.canUseProCloudSync(entitlement: upgraded))
        XCTAssertTrue(policy.isAllowed(.proThemesAndPDF, entitlement: upgraded))
    }

    func testUnknownProductIDsIgnored() async {
        let manager = StoreKitManager()
        let state = await manager.applyVerifiedEntitlements(["com.unknown.product"])
        XCTAssertFalse(state.isPro)
        XCTAssertTrue(state.activeProductIDs.isEmpty)
    }
}
