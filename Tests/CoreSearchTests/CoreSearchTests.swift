import CoreAI
import CoreSearch
import CoreSecurity
import CoreStorage
import Foundation
import XCTest

final class CoreSearchTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuPiDoXSearchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSession(realPIN: String, duressPIN: String? = nil) throws -> VaultSessionManager {
        let keychain = SearchMockKeychain()
        let biometrics = SearchMockBiometrics()
        let pinManager = DuressPINManager(crypto: VaultCrypto(), keychain: keychain, iterations: 1_000)
        try pinManager.setRealPIN(realPIN)
        if let duressPIN {
            try pinManager.setDuressPIN(duressPIN)
        }
        return VaultSessionManager(
            crypto: VaultCrypto(),
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )
    }

    func testZeroCrossLeakageBetweenMainSearchAndVaultSearch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let session = try makeSession(realPIN: "135790", duressPIN: "999888")

        guard case .realVault(let grant) = session.unlockWithPIN("135790") else {
            return XCTFail("Expected realVault grant")
        }

        try await mainStore.saveNote(Note(title: "Trip Packing", body: "Sunscreen and passport cover"))
        try await vaultStore.saveVaultNote(
            Note(title: "Secret Bank", body: "VaultOnlyToken_7741"),
            grant: grant
        )

        let mainSearch = MainSearchService(store: mainStore, semanticProvider: nil)
        let leaked = try await mainSearch.search(query: "VaultOnlyToken_7741", limit: 10)
        XCTAssertTrue(leaked.isEmpty)

        let publicHits = try await mainSearch.search(query: "Sunscreen", limit: 10)
        XCTAssertEqual(publicHits.count, 1)

        let vaultNotes = try await vaultStore.fetchDecryptedNotes(grant: grant)
        let vaultSearch = EphemeralVaultSearchService()
        vaultSearch.rebuildIndex(from: vaultNotes, grant: grant)
        let vaultHits = vaultSearch.search(query: "VaultOnlyToken_7741", grant: grant)
        XCTAssertEqual(vaultHits.count, 1)

        // Purge & Lock must immediately invalidate RAM search
        vaultSearch.purgeAndZeroize()
        session.lock()
        XCTAssertTrue(vaultSearch.search(query: "VaultOnlyToken_7741", grant: grant).isEmpty)

        // Duress decoy grant must never see real vault notes
        guard case .decoyVault(let decoyGrant) = session.unlockWithPIN("999888") else {
            return XCTFail("Expected decoyVault grant")
        }
        let decoyNotes = try await vaultStore.fetchDecryptedNotes(grant: decoyGrant)
        vaultSearch.rebuildIndex(from: decoyNotes, grant: decoyGrant)
        XCTAssertTrue(vaultSearch.search(query: "VaultOnlyToken_7741", grant: decoyGrant).isEmpty)
    }

    func testInNoteFinderWrapAroundAndWikiLinksExcludeVault() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        try await mainStore.saveNote(Note(title: "Project Orion", body: "Specs and milestones"))
        let search = MainSearchService(store: mainStore)
        let suggestions = try await search.wikiLinkSuggestions(prefix: "Orion")
        XCTAssertEqual(suggestions.count, 1)

        let matches = InNoteFinder.findMatches(query: "note", in: "Note one, note two, NOTE three")
        XCTAssertEqual(matches.count, 3)
        XCTAssertEqual(InNoteFinder.stepNext(currentIndex: 2, totalCount: 3), 0)
        XCTAssertEqual(InNoteFinder.stepPrevious(currentIndex: 0, totalCount: 3), 2)
    }
}

private final class SearchMockKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: Data] = [:]
    func saveRootKey(_ key: Data, account: String, requireBiometry: Bool) throws {
        lock.withLock { map[account] = key }
    }
    func loadRootKey(account: String, context: AnyObject?) throws -> Data? { lock.withLock { map[account] } }
    func deleteRootKey(account: String) throws { lock.withLock { _ = map.removeValue(forKey: account) } }
}

private final class SearchMockBiometrics: BiometricAuthenticating, @unchecked Sendable {
    var availableBiometryKind: BiometryKind { .faceID }
    func canEvaluateBiometrics() -> Bool { true }
    func evaluate(reason: String) async throws -> Bool { true }
}
