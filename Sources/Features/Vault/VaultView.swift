import CoreAI
import CoreSearch
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct VaultView: View {
    @State private var pinInput = ""
    @State private var vaultQuery = ""
    @State private var activeGrant: VaultAccessGrant?
    @State private var results: [VaultSearchHit] = []
    private let sessionManager: VaultSessionManager
    private let vaultSearch: EphemeralVaultSearchService

    public init(sessionManager: VaultSessionManager, vaultSearch: EphemeralVaultSearchService) {
        self.sessionManager = sessionManager
        self.vaultSearch = vaultSearch
    }

    public var body: some View {
        NavigationStack {
            if let grant = activeGrant {
                List(results) { hit in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.title).font(.headline)
                        Text(hit.snippet).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .searchable(text: $vaultQuery, prompt: "Search Secret Vault...")
                .onChange(of: vaultQuery) {
                    Task { results = (try? await vaultSearch.search(query: vaultQuery, grant: grant)) ?? [] }
                }
                .toolbar {
                    Button("Lock") {
                        Task {
                            await vaultSearch.purgeAndZeroize()
                            await sessionManager.lock()
                            activeGrant = nil
                            vaultQuery = ""
                            results = []
                        }
                    }
                    .accessibilityLabel("Lock Secret Vault")
                }
                .navigationTitle("Secret Vault")
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "lock.shield.fill").font(.largeTitle)
                    Text("Secret Vault Locked").font(.headline)
                    SecureField("Enter Vault PIN", text: $pinInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 240)
                    Button("Unlock") {
                        let pin = pinInput
                        pinInput = ""
                        Task {
                            if let outcome = try? await sessionManager.unlockWithPIN(pin) {
                                switch outcome {
                                case .realVault(let grant), .decoyVault(let grant):
                                    activeGrant = grant
                                case .rateLimited, .denied:
                                    break
                                }
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
                .navigationTitle("Secret Vault")
            }
        }
    }
}
