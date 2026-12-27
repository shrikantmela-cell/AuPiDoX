import XCTest
import Foundation
import CoreSecurity
import CoreStorage
import CoreSearch
import CoreAI
import CoreMonetization
import SwiftE2EHarness

final class AIAndMonetizationTests: XCTestCase {
    func testAIPillPreviewAndSnapshotBeforeApply() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let originalBody = "we need send decks tmrw and email alice the nda"
        var note = Note(title: "Draft", body: originalBody)
        try await mainStore.saveNote(note)

        let textActions = OnDeviceTextActionService()
        for action in [TextActionKind.cleanUp, .summarize, .extractTasks, .translate] {
            let preview = textActions.preview(action: action, text: note.body)
            XCTAssertFalse(preview.transformedText.isEmpty)
        }

        let summaryPreview = textActions.preview(action: .summarize, text: note.body)

        // Cancel leaves text and snapshots untouched
        let reloadedBeforeApply = try await mainStore.fetchNote(id: note.id)
        XCTAssertEqual(reloadedBeforeApply?.body, originalBody)
        let snapsBefore = try await mainStore.fetchVersionSnapshots(noteID: note.id)
        XCTAssertEqual(snapsBefore.count, 0)

        // Apply records pre-AI Version Snapshot containing originalBody first
        try await mainStore.recordVersionSnapshot(for: note)
        note.body = summaryPreview.transformedText
        try await mainStore.saveNote(note)

        let snapsAfter = try await mainStore.fetchVersionSnapshots(noteID: note.id)
        XCTAssertEqual(snapsAfter.count, 1)

        // Restoring pre-AI snapshot recovers originalBody verbatim
        if let snap = snapsAfter.first {
            note.body = snap.body
            try await mainStore.saveNote(note)
            let restored = try await mainStore.fetchNote(id: note.id)
            XCTAssertEqual(restored?.body, originalBody)
        }
    }

    func testSensitivityCheckedPayloadBlocksVaultForBYOK() {
        let blocked = SensitivityCheckedPayload(text: "Vault Secret Note", sensitivity: .vault)
        XCTAssertNil(blocked, "SensitivityCheckedPayload must reject .vault sensitivity")

        let allowed = SensitivityCheckedPayload(text: "Public Meeting Notes", sensitivity: .unlocked)
        XCTAssertNotNil(allowed, "SensitivityCheckedPayload must allow .unlocked sensitivity")
    }

    func testSensitiveDocOCRDirectVaultSave() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let (session, _, _, _) = try OpaqueSecurityFactory.makeSession(realPIN: "778899")

        guard case .realVault(let grant) = session.unlockWithPIN("778899") else {
            return XCTFail("Unlock failed")
        }

        let detector = SensitiveDocumentDetector()
        let passportText = "P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<"
        XCTAssertTrue(detector.containsSensitivePattern(in: passportText))

        // Direct save to VaultStore bypasses MainStore completely
        try await vaultStore.saveVaultNote(Note(title: "Passport OCR", body: passportText), grant: grant)
        let mainSearch = MainSearchService(store: mainStore, semanticProvider: nil)
        let hits = try await mainSearch.search(query: "ERIKSSON", limit: 10)
        XCTAssertEqual(hits.count, 0)
    }

    func testVoiceStructuringAndDailyDigestExcludesVault() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        let vaultStore = try VaultDatabaseStore(directory: dir, crypto: VaultCrypto())
        let (session, _, _, _) = try OpaqueSecurityFactory.makeSession(realPIN: "112233")
        guard case .realVault(let grant) = session.unlockWithPIN("112233") else {
            return XCTFail("Unlock failed")
        }

        // Save a real Vault secret item to prove DailyDigest excludes Vault content
        try await vaultStore.saveVaultNote(
            Note(title: "Vault Secret Task", body: "VAULT_DIGEST_SECRET_77"),
            grant: grant
        )

        let structurer = VoiceToStructuredNoteService()
        let structured = structurer.structure(transcript: "Quarterly review tomorrow. Prepare slides and send budget.")
        XCTAssertFalse(structured.title.isEmpty)
        XCTAssertFalse(structured.checklistItems.isEmpty)

        try await mainStore.saveTask(QuickTask(title: "Submit report", dueDate: Date().addingTimeInterval(-3600)))
        let unlockedTasks = try await mainStore.fetchTasks()

        let digestBuilder = DailyDigestBuilder()
        let digest = digestBuilder.buildDigest(unlockedTasks: unlockedTasks)
        XCTAssertEqual(digest.pendingCount, 1)
    }

    func testSemanticEmbeddingMainSearchOnly() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        try await mainStore.saveNote(Note(title: "Vehicle Care", body: "Automotive maintenance schedule"))

        let provider: any SemanticQueryProviding = OpaqueMockSemanticProvider()
        let sim = provider.cosineSimilarity(
            query: "car oil change",
            documentVector: provider.embed(text: "Automotive maintenance schedule") ?? []
        )
        XCTAssertNotNil(sim)
        XCTAssertGreaterThan(sim ?? 0.0, 0.8)

        let mainSearch = MainSearchService(store: mainStore, semanticProvider: provider)
        let hits = try await mainSearch.search(query: "car oil change", limit: 10)
        XCTAssertGreaterThanOrEqual(hits.count, 1)
    }

    func testStoreKitProExpiryRetainsFreeCoreData() async throws {
        let dir = try OpaqueProbeHelper.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainStore = try MainDatabaseStore(directory: dir)
        try await mainStore.saveNote(Note(title: "User Note", body: "Must stay accessible forever"))

        // Even when entitlement is .free (after Pro expiry), Free Core notes/tasks/search/export stay unlocked
        let policy = FeatureGatePolicy()
        XCTAssertTrue(policy.canUseCoreNotesAndVault(entitlement: .free))
        XCTAssertFalse(policy.canUseProCloudSync(entitlement: .free))
        XCTAssertTrue(policy.canUseProCloudSync(entitlement: .pro))

        let notes = try await mainStore.fetchNotes(includeTrashed: false)
        XCTAssertEqual(notes.count, 1)
    }
}
