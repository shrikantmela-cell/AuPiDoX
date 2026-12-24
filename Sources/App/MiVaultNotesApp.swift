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

    static var mainDBURL: URL {
        supportDirectory.appendingPathComponent("main_notes.json")
    }

    static var vaultDBURL: URL {
        supportDirectory.appendingPathComponent("vault_blobs.json")
    }

    static func loadOrCreateRootKey() -> Data {
        let keychain = SecurityKeychainStore(service: "com.aupidox.app.vault")
        let account = "vault-root-key-v1"
        if let existing = try? keychain.loadRootKey(account: account), existing.count == 32 {
            return existing
        }
        let generated = (try? PlatformVaultCrypto().randomBytes(count: 32)) ?? Data(repeating: 0x5A, count: 32)
        try? keychain.saveRootKey(generated, account: account, requireBiometry: false)
        return generated
    }
}

@main
struct MiVaultNotesApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var showPrivacyBlur = false
    @State private var showVault = false
    @State private var showSettings = false
    @State private var showEditor = false
    @State private var editingNoteID: UUID?
    @State private var draftTitle = ""
    @State private var draftBody = ""
    @State private var draftPinned = false
    @State private var draftTag = "personal"
    @State private var refreshID = UUID()

    private let mainDB: MainDatabase
    private let vaultDB: VaultDatabase
    private let storeManager = StoreKitManager()
    private let sessionManager: VaultSessionManager
    private let vaultSearch = EphemeralVaultSearchService()
    private let widgetSnapshotStore = WidgetSnapshotStore()

    init() {
        let session = VaultSessionManager(biometrics: LocalAuthenticationBiometrics())
        let rootKey = AppStoragePaths.loadOrCreateRootKey()
        self.sessionManager = session
        self.mainDB = MainDatabase(storageURL: AppStoragePaths.mainDBURL)
        self.vaultDB = VaultDatabase(
            sessionManager: session,
            rootKey: rootKey,
            storageURL: AppStoragePaths.vaultDBURL
        )
    }

    var body: some Scene {
        let mainSearch = MainSearchService(store: mainDB, semanticProvider: OnDeviceSemanticEmbedder())
        WindowGroup {
            ZStack {
                HomeView(
                    mainDB: mainDB,
                    searchService: mainSearch,
                    onOpenVault: { showVault = true },
                    onOpenSettings: { showSettings = true },
                    onCreateNote: {
                        editingNoteID = nil
                        draftTitle = ""
                        draftBody = ""
                        draftPinned = false
                        draftTag = "personal"
                        showEditor = true
                    },
                    onSelectNote: { note in
                        editingNoteID = note.id
                        draftTitle = note.title
                        draftBody = note.body
                        draftPinned = note.isPinned
                        draftTag = note.tags.first ?? "personal"
                        showEditor = true
                    },
                    onDataChanged: {
                        Task { await syncWidgetSnapshot() }
                    }
                )
                .id(refreshID)
                .sheet(isPresented: $showVault) {
                    VaultView(
                        sessionManager: sessionManager,
                        vaultDB: vaultDB,
                        vaultSearch: vaultSearch
                    )
                }
                .sheet(isPresented: $showSettings) {
                    NavigationStack { SettingsView(storeManager: storeManager) }
                }
                .sheet(isPresented: $showEditor) {
                    NavigationStack {
                        EditorView(
                            title: $draftTitle,
                            bodyText: $draftBody,
                            isPinned: $draftPinned,
                            selectedTag: $draftTag,
                            onSave: {
                                Task { await saveDraftNote() }
                            },
                            onDelete: editingNoteID == nil ? nil : {
                                Task { await deleteEditingNote() }
                            }
                        )
                    }
                }

                if showPrivacyBlur {
                    Rectangle()
                        .fill(MiTheme.royalNavy.opacity(0.96))
                        .ignoresSafeArea()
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
            }
            .task {
                await storeManager.startTransactionListener()
                _ = try? await storeManager.syncCurrentEntitlements()
                await syncWidgetSnapshot()
            }
            .onChange(of: scenePhase) { _, nextPhase in
                let shouldBlur = nextPhase != .active
                withAnimation(.easeInOut(duration: 0.18)) {
                    showPrivacyBlur = shouldBlur
                }
                if shouldBlur {
                    Task {
                        await vaultSearch.purgeAndZeroize()
                        await sessionManager.lock()
                        await syncWidgetSnapshot()
                    }
                }
            }
        }
    }

    private func saveDraftNote() async {
        let now = Date()
        let note = Note(
            id: editingNoteID ?? UUID(),
            title: draftTitle,
            body: draftBody,
            tags: [draftTag],
            isPinned: draftPinned,
            boundary: .main,
            updatedAt: now
        )
        try? await mainDB.saveNote(note)
        if let vec = OnDeviceSemanticEmbedder().embed(text: "\(note.title) \(note.body)") {
            try? await mainDB.saveSemanticVector(vec, for: note.id)
        }
        await syncWidgetSnapshot()
        showEditor = false
        refreshID = UUID()
    }

    private func deleteEditingNote() async {
        if let id = editingNoteID {
            try? await mainDB.moveToTrash(noteID: id)
            await syncWidgetSnapshot()
        }
        showEditor = false
        refreshID = UUID()
    }

    private func syncWidgetSnapshot() async {
        let allNotes = (try? await mainDB.fetchAllNotes(includeDeleted: false)) ?? []
        let allTasks = (try? await mainDB.fetchTasks()) ?? []
        try? await widgetSnapshotStore.writeToAppGroup(from: allNotes, tasks: allTasks)
    }
}
