import CoreAI
import CoreMonetization
import CoreSearch
import CoreSecurity
import CoreStorage
import DesignSystem
import FeatureEditor
import FeatureHome
import FeatureOnboarding
import FeatureSettings
import FeatureTasks
import FeatureVault
import SwiftUI

private enum AppStoragePaths {
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("AuPiDoX", isDirectory: true)
    }
}

@main
struct AuPiDoXApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("aupidox.hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showPrivacyBlur = false
    @State private var showVault = false
    @State private var showSettings = false
    @State private var showEditor = false
    @State private var captureMode: EditorCaptureSheet.Mode?
    @State private var editingNoteID: UUID?
    @State private var draftTitle = ""
    @State private var draftBody = ""
    @State private var draftPinned = false
    @State private var draftTag = "personal"
    @State private var draftTint: PaperTint = .defaultPaper
    @State private var draftSelfDestruct: SelfDestructTimer?
    @State private var draftSnapshots: [NoteVersionSnapshot] = []
    @State private var refreshID = UUID()
    @State private var appAlertMessage: String?

    private let mainDB: MainDatabaseStore
    private let vaultDB: VaultDatabaseStore
    private let storeManager = StoreKitManager()
    private let sessionManager: VaultSessionManager
    private let vaultSearch = EphemeralVaultSearchService()
    private let widgetSnapshotStore = WidgetSnapshotStore()
    private let backupService: BackupExportService
    private let clipboardGuard: ClipboardGuard?

    init() {
        let directory = AppStoragePaths.supportDirectory
        let crypto = VaultCrypto()
        let keychain = SecurityKeychainStore(service: "com.aupidox.app.vault")
        let biometrics = LocalAuthenticationBiometricAuth()
        let pinManager = DuressPINManager(crypto: crypto, keychain: keychain)
        let session = VaultSessionManager(
            crypto: crypto,
            keychain: keychain,
            biometrics: biometrics,
            duressPINManager: pinManager
        )
        self.sessionManager = session
        do {
            let main = try MainDatabaseStore(directory: directory)
            let vault = try VaultDatabaseStore(directory: directory, crypto: crypto, sessionManager: session)
            self.mainDB = main
            self.vaultDB = vault
            self.backupService = BackupExportService(mainStore: main, vaultStore: vault, crypto: crypto)
        } catch {
            let fallbackDir = FileManager.default.temporaryDirectory.appendingPathComponent("AuPiDoXFallback")
            let main = (try? MainDatabaseStore(directory: fallbackDir))
            let vault = (try? VaultDatabaseStore(directory: fallbackDir, crypto: crypto, sessionManager: session))
            let msg = "Unable to initialize SQLite stores: \(error)"
            preconditionFailure("\(msg), \(String(describing: main)), \(String(describing: vault))")
        }
        #if canImport(UIKit)
        self.clipboardGuard = ClipboardGuard()
        #else
        self.clipboardGuard = nil
        #endif
    }

    var body: some Scene {
        let mainSearch = MainSearchService(store: mainDB, semanticProvider: OnDeviceSemanticEmbedder())
        WindowGroup {
            ZStack {
                mainHomeView(searchService: mainSearch)
                    .id(refreshID)
                    .sheet(isPresented: .constant(!hasCompletedOnboarding)) {
                        OnboardingView { hasCompletedOnboarding = true }
                    }
                    .sheet(isPresented: $showVault) {
                        VaultView(
                            sessionManager: sessionManager,
                            vaultDB: vaultDB,
                            vaultSearch: vaultSearch,
                            clipboardGuard: clipboardGuard
                        )
                    }
                    .sheet(isPresented: $showSettings) {
                        NavigationStack {
                            SettingsView(
                                storeManager: storeManager,
                                sessionManager: sessionManager,
                                backupService: backupService
                            )
                        }
                    }
                    .sheet(item: $captureMode) { mode in
                        captureSheet(mode: mode)
                    }
                    .sheet(isPresented: $showEditor) {
                        editorSheet(searchService: mainSearch)
                    }

                if showPrivacyBlur {
                    privacyShieldOverlay
                }
            }
            .alert(
                "Storage Error",
                isPresented: Binding(
                    get: { appAlertMessage != nil },
                    set: { if !$0 { appAlertMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) { appAlertMessage = nil }
            } message: {
                Text(appAlertMessage ?? "")
            }
            .task {
                await storeManager.startTransactionListener()
                _ = try? await storeManager.syncCurrentEntitlements()
                await syncWidgetSnapshot()
            }
            .onChange(of: scenePhase) { _, nextPhase in
                handleScenePhaseChange(nextPhase)
            }
        }
    }

    private func mainHomeView(searchService: MainSearchService) -> some View {
        HomeView(
            mainDB: mainDB,
            searchService: searchService,
            onOpenVault: { showVault = true },
            onOpenSettings: { showSettings = true },
            onCreateNote: { openBlankEditor() },
            onVoiceCapture: { captureMode = .voice },
            onScanDocument: { captureMode = .scan },
            onSelectNote: { note in Task { await openExistingNote(note) } },
            onMoveToVault: { _ in showVault = true },
            onDataChanged: { Task { await syncWidgetSnapshot() } }
        )
    }

    private func captureSheet(mode: EditorCaptureSheet.Mode) -> some View {
        EditorCaptureSheet(
            mode: mode,
            onInsertUnlocked: { title, body in
                editingNoteID = nil
                draftTitle = title
                draftBody = body
                showEditor = true
            },
            onSaveToVault: { title, body in
                Task {
                    if let grant = sessionManager.activeGrant {
                        try? await vaultDB.saveVaultNote(
                            Note(title: title, body: body, boundary: .vault),
                            grant: grant
                        )
                    } else {
                        showVault = true
                    }
                }
            }
        )
    }

    private func editorSheet(searchService: MainSearchService) -> some View {
        NavigationStack {
            EditorView(
                noteID: editingNoteID,
                title: $draftTitle,
                bodyText: $draftBody,
                isPinned: $draftPinned,
                selectedTag: $draftTag,
                paperTint: $draftTint,
                selfDestruct: $draftSelfDestruct,
                snapshots: draftSnapshots,
                searchService: searchService,
                onSave: { Task { await saveDraftNote() } },
                onSnapshotBeforeAI: { Task { await recordPreAISnapshot() } },
                onRestoreSnapshot: { snap in
                    draftTitle = snap.title
                    draftBody = snap.body
                },
                onOpenLinkedNote: { linkedID in
                    Task {
                        if let linked = try? await mainDB.fetchNote(id: linkedID) {
                            await openExistingNote(linked)
                        }
                    }
                },
                onDelete: editingNoteID == nil ? nil : { Task { await deleteEditingNote() } },
                onMoveToVault: editingNoteID == nil ? nil : { Task { await moveEditingNoteToVault() } }
            )
        }
    }

    private func handleScenePhaseChange(_ nextPhase: ScenePhase) {
        let shouldBlur = (nextPhase == .inactive || nextPhase == .background)
        withAnimation(.easeInOut(duration: 0.18)) {
            showPrivacyBlur = shouldBlur
        }
        if nextPhase == .background {
            sessionManager.handleAppDidEnterBackground()
            vaultSearch.purgeAndZeroize()
            Task { await syncWidgetSnapshot() }
        } else if nextPhase == .inactive {
            vaultSearch.purgeAndZeroize()
            sessionManager.lock()
        }
    }

    private var privacyShieldOverlay: some View {
        Rectangle()
            .fill(MiTheme.royalNavy.opacity(0.96))
            .ignoresSafeArea()
            .blur(radius: 0)
            .overlay(
                VStack(spacing: 12) {
                    Image("AuPiDoXLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 22))
                    Text("AuPiDoX")
                        .font(.title2.bold())
                        .foregroundStyle(MiTheme.brandGold)
                    Text("Infinite Wisdom, Sealed in Gold")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
            )
            .accessibilityLabel("AuPiDoX privacy shield active")
    }

    private func openBlankEditor() {
        editingNoteID = nil
        draftTitle = ""
        draftBody = ""
        draftPinned = false
        draftTag = "personal"
        draftTint = .defaultPaper
        draftSelfDestruct = nil
        draftSnapshots = []
        showEditor = true
    }

    private func openExistingNote(_ note: Note) async {
        editingNoteID = note.id
        draftTitle = note.title
        draftBody = note.body
        draftPinned = note.isPinned
        draftTag = note.tags.first ?? "personal"
        draftTint = note.paperTint
        draftSelfDestruct = nil
        draftSnapshots = (try? await mainDB.fetchVersionSnapshots(noteID: note.id)) ?? []
        showEditor = true
    }

    private func recordPreAISnapshot() async {
        guard let id = editingNoteID else { return }
        let snap = NoteVersionSnapshot(noteID: id, title: draftTitle, body: draftBody, reason: "Pre-AI Snapshot")
        try? await mainDB.saveVersionSnapshot(snap)
        draftSnapshots = (try? await mainDB.fetchVersionSnapshots(noteID: id)) ?? []
    }

    private func saveDraftNote() async {
        let now = Date()
        let expiresAt = draftSelfDestruct.map { now.addingTimeInterval(TimeInterval($0.rawValue)) }
        let note = Note(
            id: editingNoteID ?? UUID(),
            title: draftTitle,
            body: draftBody,
            tags: [draftTag],
            isPinned: draftPinned,
            paperTint: draftTint,
            boundary: .main,
            expiresAt: expiresAt,
            updatedAt: now
        )
        do {
            try await mainDB.saveNote(note)
            if let vec = OnDeviceSemanticEmbedder().embed(text: "\(note.title) \(note.body)") {
                try await mainDB.saveSemanticVector(vec, for: note.id)
            }
            await syncWidgetSnapshot()
            showEditor = false
            refreshID = UUID()
        } catch {
            appAlertMessage = "Could not save note to device storage. Your edits are preserved."
        }
    }

    private func deleteEditingNote() async {
        guard let id = editingNoteID else {
            showEditor = false
            return
        }
        do {
            try await mainDB.moveToTrash(noteID: id)
            await syncWidgetSnapshot()
            showEditor = false
            refreshID = UUID()
        } catch {
            appAlertMessage = "Could not move note to trash. Please try again."
        }
    }

    private func moveEditingNoteToVault() async {
        guard let id = editingNoteID else { return }
        if let grant = sessionManager.activeGrant {
            let mover = NoteMover(mainStore: mainDB, vaultStore: vaultDB)
            do {
                try await mover.moveToVault(noteID: id, grant: grant)
                await syncWidgetSnapshot()
                showEditor = false
                refreshID = UUID()
            } catch {
                appAlertMessage = "Could not seal note into Secret Vault."
            }
        } else {
            showEditor = false
            showVault = true
        }
    }

    private func syncWidgetSnapshot() async {
        let allNotes = (try? await mainDB.fetchNotes(includeTrashed: false)) ?? []
        let allTasks = (try? await mainDB.fetchTasks()) ?? []
        try? await widgetSnapshotStore.writeToAppGroup(from: allNotes, tasks: allTasks)
    }
}

extension EditorCaptureSheet.Mode: Identifiable {
    public var id: Int {
        switch self {
        case .voice: return 1
        case .scan: return 2
        }
    }
}
