import CoreMonetization
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct SettingsView: View {
    private let storeManager: StoreKitManager
    @State private var products: [StoreProductInfo] = []
    @State private var statusMessage = ""
    @State private var isPro = false

    public init(storeManager: StoreKitManager) {
        self.storeManager = storeManager
    }

    public var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image("AuPiDoXLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AuPiDoX")
                            .font(.headline)
                            .foregroundStyle(MiTheme.royalNavy)
                        Text("Infinite Wisdom, Sealed in Gold")
                            .font(.caption)
                            .foregroundStyle(MiTheme.brandGold)
                        if isPro {
                            Text("Pro Supporter Active")
                                .font(.caption2.bold())
                                .foregroundStyle(.green)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Trust Charter") {
                Text("Zero ads. Zero tracking. Local notes, Secret Vault, search, and exports stay free forever.")
                    .font(.footnote)
            }

            Section("AuPiDoX Pro") {
                ForEach(products) { product in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(product.displayName)
                                .font(.subheadline.weight(.semibold))
                            if let period = product.subscriptionPeriodLabel {
                                Text("Auto-renewing \(period)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("One-time purchase")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(product.displayPrice) {
                            Task {
                                do {
                                    let state = try await storeManager.purchase(product.id)
                                    isPro = state.isPro
                                    statusMessage = "Thank you for supporting AuPiDoX!"
                                } catch {
                                    statusMessage = "Purchase did not complete."
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MiTheme.royalNavy)
                    }
                }
                Button("Restore Purchases") {
                    Task {
                        do {
                            let state = try await storeManager.restorePurchases()
                            isPro = state.isPro
                            statusMessage = state.isPro ? "Pro restored." : "No active purchases found."
                        } catch {
                            statusMessage = "Unable to restore purchases right now."
                        }
                    }
                }
                if !statusMessage.isEmpty {
                    Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Legal & Support") {
                Text("Privacy Policy, Terms of Use, and Support URLs are configured prior to App Store release.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Settings")
        .task {
            products = (try? await storeManager.loadProducts()) ?? []
            isPro = await storeManager.currentEntitlement.isPro
        }
    }
}
