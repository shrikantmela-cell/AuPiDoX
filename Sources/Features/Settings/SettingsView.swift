import CoreMonetization
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct SettingsView: View {
    private let storeManager: StoreKitManager
    @State private var products: [StoreProductInfo] = []
    @State private var statusMessage = ""

    public init(storeManager: StoreKitManager) {
        self.storeManager = storeManager
    }

    public var body: some View {
        Form {
            Section("Trust Charter") {
                Text("Zero ads. Zero tracking. Your local notes, Secret Vault, search, and exports remain free forever.")
                    .font(.footnote)
            }
            Section("Optional Pro Supporter") {
                ForEach(products) { product in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(product.displayName)
                            if let period = product.subscriptionPeriodLabel {
                                Text("Auto-renewing \(period)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(product.displayPrice) {
                            Task {
                                _ = try? await storeManager.purchase(product.id)
                                statusMessage = "Purchase updated."
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                Button("Restore Purchases") {
                    Task {
                        _ = try? await storeManager.restorePurchases()
                        statusMessage = "Purchases restored."
                    }
                }
                if !statusMessage.isEmpty {
                    Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                }
                Link("Privacy Policy", destination: URL(string: "https://example.com/mivaultnotes/privacy")!)
                Link("Terms of Use", destination: URL(string: "https://example.com/mivaultnotes/terms")!)
            }
        }
        .navigationTitle("Settings")
        .task {
            products = (try? await storeManager.loadProducts()) ?? []
        }
    }
}
