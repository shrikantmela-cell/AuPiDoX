import CoreAI
import CoreSearch
import CoreSecurity
import CoreStorage
import Foundation
import XCTest

private struct MockBio: BiometricAuthenticating {
    func canEvaluateBiometrics() -> Bool { true }
    func evaluate(reason: String) async throws -> Bool { true }
}

final class CoreSearchTests: XCTestCase {
    func testZeroLeakageBetweenMainSearchAndVault() async throws {
        let crypto = PlatformVaultCrypto()
        let rootKey = try crypto.randomBytes(count: 32)
        let session = VaultSessionManager(biometrics: MockBio())
        let grant = try await session.unlockWithBiometrics()

        let mainDB = MainDatabase()
        let vaultDB = VaultDatabase(crypto: crypto, sessionManager: session, rootKey: rootKey)
        let mainSearch = MainSearchService(store: mainDB, semanticProvider: OnDeviceSemanticEmbedder())
        let vaultSearch = EphemeralVaultSearchService()

        let publicNote = Note(title: "Grocery List", body: "Buy oat milk", boundary: .main)
        let secretNote = Note(title: "Secret Key", body: "obsidian-quantum-4242", boundary: .vault)

        try await mainDB.saveNote(publicNote)
        try await vaultDB.saveEncryptedNote(secretNote, grant: grant)
        await vaultSearch.rebuildIndex(from: try await vaultDB.fetchDecryptedNotes(grant: grant), grant: grant)

        // Main Search MUST return zero hits for Vault content even while unlocked.
        let mainHits = try await mainSearch.search(query: "obsidian-quantum-4242")
        XCTAssertTrue(mainHits.isEmpty)

        // Vault Search MUST find it while unlocked.
        let vaultHits = try await vaultSearch.search(query: "obsidian-quantum-4242", grant: grant)
        XCTAssertEqual(vaultHits.count, 1)

        // Purge & zeroize MUST invalidate the RAM index immediately.
        await vaultSearch.purgeAndZeroize()
        do {
            _ = try await vaultSearch.search(query: "obsidian-quantum-4242", grant: grant)
            XCTFail("Expected invalidGrant after purgeAndZeroize()")
        } catch let error as CoreSecurityError {
            XCTAssertEqual(error, .invalidGrant)
        }
    }

    func testInNoteFinderWrapAround() {
        let finder = InNoteFinder()
        let text = "note one, Note two, NOTE three"
        let ranges = finder.findMatches(query: "note", in: text)
        XCTAssertEqual(ranges.count, 3)
        XCTAssertEqual(finder.stepNext(currentIndex: 2, totalMatches: 3), 0)
        XCTAssertEqual(finder.stepPrevious(currentIndex: 0, totalMatches: 3), 2)
    }
}
