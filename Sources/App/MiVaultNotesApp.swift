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

@main
struct MiVaultNotesApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var showPrivacyBlur = false
    @State private var showVault = false
    @State private var showSettings = false
    @State private var showEditor = false
    @State private var draftTitle = ""
    @State private var draftBody = ""

    private let mainDB = MainDatabase()
    private let storeManager = StoreKitManager()
    private let sessionManager = VaultSessionManager(biometrics: LocalAuthenticationBiometrics())
    private let vaultSearch = EphemeralVaultSearchService()

    var body: some Scene {
        let mainSearch = MainSearchService(store: mainDB, semanticProvider: OnDeviceSemanticEmbedder())
        WindowGroup {
            ZStack {
                HomeView(
                    searchService: mainSearch,
                    onOpenVault: { showVault = true },
                    onOpenSettings: { showSettings = true },
                    onCreateNote: {
                        draftTitle = ""
                        draftBody = ""
                        showEditor = true
                    }
                )
                .sheet(isPresented: $showVault) {
                    VaultView(sessionManager: sessionManager, vaultSearch: vaultSearch)
                }
                .sheet(isPresented: $showSettings) {
                    NavigationStack { SettingsView(storeManager: storeManager) }
                }
                .sheet(isPresented: $showEditor) {
                    NavigationStack { EditorView(title: $draftTitle, bodyText: $draftBody) }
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
                    }
                }
            }
        }
    }
}
