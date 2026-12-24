import CoreAI
import CoreMonetization
import CoreSearch
import CoreSecurity
import CoreStorage
import FeatureEditor
import FeatureHome
import FeatureOnboarding
import FeatureSettings
import FeatureTasks
import FeatureVault
import SwiftUI

private struct DefaultBiometrics: BiometricAuthenticating {
    func canEvaluateBiometrics() -> Bool { false }
    func evaluate(reason: String) async throws -> Bool { false }
}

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
    private let sessionManager = VaultSessionManager(biometrics: DefaultBiometrics())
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
                        .fill(.ultraThinMaterial)
                        .ignoresSafeArea()
                        .overlay(Image(systemName: "lock.shield").font(.largeTitle))
                        .accessibilityLabel("Privacy shield active")
                }
            }
            .onChange(of: scenePhase) { _, nextPhase in
                let shouldBlur = nextPhase != .active
                showPrivacyBlur = shouldBlur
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
