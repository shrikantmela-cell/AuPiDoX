import XCTest
import Foundation
import CoreSecurity
import CoreStorage
import CoreSearch
import CoreAI
import SwiftE2EHarness

final class DualBoundarySearchTests: XCTestCase {
    func testMainSearchExcludesVaultNotes() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let _: any MainNoteStoring = mainStore
        let _: any MainSearchableStore = mainStore

        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let _: any VaultSearchableStore = vaultStore

        let (session, _, _, _) = try OpaqueSecurityFactory.makeSession(realPIN: "111222")
        guard case .realVault(let grant) = session.unlockWithPIN("111222") else {
            return XCTFail("Failed to unlock Vault")
        }

        try await mainStore.saveNote(Note(title: "Grocery List", body: "Buy almond milk and coffee"))
        try await vaultStore.saveVaultNote(
            Note(title: "Offshore Account", body: "ZirconiumVaultCanary_991"),
            grant: grant
        )

        let mainSearch = MainSearchService(store: mainStore, semanticProvider: OpaqueMockSemanticProvider())
        let canaryQuery = OpaqueProbeHelper.specStringParam("T2-F19-01", key: "query") ?? "ZirconiumVaultCanary_991"
        let vaultHits = try await mainSearch.search(query: "ZirconiumVaultCanary_991", limit: 20)
        XCTAssertEqual(vaultHits.count, 0, "MainSearchService must return 0 results for Vault-only keywords")
        if canaryQuery != "ZirconiumVaultCanary_991" {
            let paramHits = try await mainSearch.search(query: canaryQuery, limit: 20)
            XCTAssertEqual(paramHits.count, 0)
        }

        let normalHits = try await mainSearch.search(query: "almond", limit: 20)
        XCTAssertEqual(normalHits.count, 1)
    }

    func testNoteMoverAtomicallyPurgesMainStoreAndFTS5() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let (session, _, _, _) = try OpaqueSecurityFactory.makeSession(realPIN: "222333")

        guard case .realVault(let grant) = session.unlockWithPIN("222333") else {
            return XCTFail("Failed to unlock Vault")
        }

        let token = "AtomicPurgeSecret_7712"
        let note = Note(title: "Tax ID", body: "Secret identifier \(token)")
        try await mainStore.saveNote(note)

        let mainSearch = MainSearchService(store: mainStore, semanticProvider: OpaqueMockSemanticProvider())
        let beforeMove = try await mainSearch.search(query: token, limit: 10)
        XCTAssertEqual(beforeMove.count, 1)

        let mover = NoteMover(mainStore: mainStore, vaultStore: vaultStore)
        try await mover.moveToVault(noteID: note.id, grant: grant)

        let afterMove = try await mainSearch.search(query: token, limit: 10)
        XCTAssertEqual(afterMove.count, 0, "Moved note must be completely purged from MainSearch")

        let mainDBURL = dir.appendingPathComponent("main_notes.sqlite")
        if FileManager.default.fileExists(atPath: mainDBURL.path) {
            XCTAssertFalse(try OpaqueProbeHelper.scanSQLiteFileForASCII(token, at: mainDBURL))
        }

        let vaultNotes = try await vaultStore.fetchDecryptedNotes(grant: grant)
        XCTAssertTrue(vaultNotes.contains(where: { $0.id == note.id && $0.body.contains(token) }))
    }

    func testEphemeralVaultSearchRequiresGrantAndPurgesOnLock() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let (session, _, _, _) = try OpaqueSecurityFactory.makeSession(realPIN: "333444")

        guard case .realVault(let grant) = session.unlockWithPIN("333444") else {
            return XCTFail("Failed to unlock Vault")
        }

        try await vaultStore.saveVaultNote(Note(title: "SSH Keys", body: "Passphrase AlphaNine"), grant: grant)
        let decrypted = try await vaultStore.fetchDecryptedNotes(grant: grant)

        let vaultSearch = EphemeralVaultSearchService()
        vaultSearch.rebuildIndex(from: decrypted, grant: grant)
        let hits = vaultSearch.search(query: "AlphaNine", grant: grant)
        XCTAssertEqual(hits.count, 1)

        vaultSearch.purgeAndZeroize()
        session.lock()
        let hitsAfterPurge = vaultSearch.search(query: "AlphaNine", grant: grant)
        XCTAssertEqual(hitsAfterPurge.count, 0, "Ephemeral RAM index must return 0 after purgeAndZeroize()")
    }

    func testDuressDecoyVaultSearchIsolation() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let (session, _, _, _) = try OpaqueSecurityFactory.makeSession(
            realPIN: "246810",
            duressPIN: "999999"
        )

        guard case .realVault(let realGrant) = session.unlockWithPIN("246810") else {
            return XCTFail("Expected .realVault unlock")
        }
        try await vaultStore.saveVaultNote(
            Note(title: "Real Master Seed", body: "RealVaultSecret_441"),
            grant: realGrant
        )
        session.lock()

        guard case .decoyVault(let decoyGrant) = session.unlockWithPIN("999999") else {
            return XCTFail("Expected .decoyVault unlock for Duress PIN")
        }
        let decoyNotes = try await vaultStore.fetchDecryptedNotes(grant: decoyGrant)
        XCTAssertFalse(
            decoyNotes.contains(where: { $0.body.contains("RealVaultSecret_441") }),
            "Decoy grant must never decrypt real Vault notes"
        )

        let vaultSearch = EphemeralVaultSearchService()
        vaultSearch.rebuildIndex(from: decoyNotes, grant: decoyGrant)
        let decoyHits = vaultSearch.search(query: "RealVaultSecret_441", grant: decoyGrant)
        XCTAssertEqual(decoyHits.count, 0, "Duress Vault search must return 0 real Vault hits")
        vaultSearch.purgeAndZeroize()
        session.lock()
    }

    func testInNoteFinderBoundariesAndWrapAround() {
        let empty = InNoteFinder.findMatches(query: "missing", in: "Alpha Beta Gamma")
        XCTAssertEqual(empty.count, 0)
        XCTAssertEqual(InNoteFinder.findMatches(query: "", in: "Alpha").count, 0)

        let repeated = Array(repeating: "match", count: 9).joined(separator: " ")
        let matches = InNoteFinder.findMatches(query: "Match", in: repeated)
        XCTAssertEqual(matches.count, 9)

        // Wrap around: 9/9 -> next -> 1/9 (0-indexed 8 -> 0) and 1/9 -> prev -> 9/9 (0 -> 8)
        XCTAssertEqual(InNoteFinder.stepNext(currentIndex: 8, totalCount: 9), 0)
        XCTAssertEqual(InNoteFinder.stepPrevious(currentIndex: 0, totalCount: 9), 8)
    }

    func testWikiLinksExcludeVaultTargets() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let (session, _, _, _) = try OpaqueSecurityFactory.makeSession(realPIN: "556677")
        guard case .realVault(let grant) = session.unlockWithPIN("556677") else {
            return XCTFail("Failed to unlock Vault")
        }

        let specNote = Note(title: "Project Alpha", body: "Links to [[Swiss Bank IBAN]] and [[Sprint Log]]")
        let sprintNote = Note(title: "Sprint Log", body: "Backlink check [[Project Alpha]]")
        try await mainStore.saveNote(specNote)
        try await mainStore.saveNote(sprintNote)

        // Populate REAL Vault notes that must NEVER appear in WikiLink autocomplete or resolution
        let secretTitle = OpaqueProbeHelper.specStringParam("T2-F14-01", key: "vault_title") ?? "Project SecretKey"
        let exactVaultTitle = OpaqueProbeHelper.specStringParam("T2-F14-02", key: "exact_vault_title") ?? "Swiss Bank IBAN"
        try await vaultStore.saveVaultNote(Note(title: secretTitle, body: "Vault secret body"), grant: grant)
        try await vaultStore.saveVaultNote(Note(title: exactVaultTitle, body: "CH93 0076 2011 6238 5295 7"), grant: grant)

        let mainSearch = MainSearchService(store: mainStore, semanticProvider: nil)
        let suggestions = try await mainSearch.search(query: "Project", limit: 10)
        XCTAssertTrue(suggestions.contains(where: { $0.title == "Project Alpha" }))
        XCTAssertTrue(suggestions.allSatisfy { $0.title != secretTitle })

        let resolvedTarget = try await mainSearch.resolveWikiLink(title: exactVaultTitle)
        XCTAssertNil(resolvedTarget, "Manual [[Vault Title]] must remain unresolved from MainSearch")

        // Moving an unlocked note into Vault must immediately exclude it from future suggestions
        let mover = NoteMover(mainStore: mainStore, vaultStore: vaultStore)
        try await mover.moveToVault(noteID: specNote.id, grant: grant)
        let afterMove = try await mainSearch.search(query: "Project", limit: 10)
        XCTAssertFalse(afterMove.contains(where: { $0.title == "Project Alpha" }))
    }
}
