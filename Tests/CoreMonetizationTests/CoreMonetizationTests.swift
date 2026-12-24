import CoreMonetization
import XCTest

final class CoreMonetizationTests: XCTestCase {
    func testFreeForeverCoreAndProGating() async {
        let policy = FeatureGatePolicy()
        XCTAssertTrue(policy.isAllowed(.localNotesAndTasks, entitlement: .free))
        XCTAssertTrue(policy.isAllowed(.secretVaultAndSearch, entitlement: .free))
        XCTAssertTrue(policy.isAllowed(.inNoteFind, entitlement: .free))
        XCTAssertTrue(policy.isAllowed(.markdownAndBackupExport, entitlement: .free))
        XCTAssertFalse(policy.isAllowed(.e2eeMultiDeviceSync, entitlement: .free))

        let manager = StoreKitManager()
        let pro = await manager.applyVerifiedEntitlements([MiVaultProductID.proAnnual.rawValue])
        XCTAssertTrue(pro.isPro)
        XCTAssertTrue(policy.isAllowed(.e2eeMultiDeviceSync, entitlement: pro))
    }

    func testUnknownProductIDsIgnored() async {
        let manager = StoreKitManager()
        let state = await manager.applyVerifiedEntitlements(["com.other.fake"])
        XCTAssertFalse(state.isPro)
        XCTAssertTrue(state.activeProductIDs.isEmpty)
    }
}
