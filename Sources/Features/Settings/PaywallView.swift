import CoreMonetization
import DesignSystem
import SwiftUI

public struct PaywallView: View {
    private let storeManager: StoreKitManager
    @State private var products: [StoreProductInfo] = []
    @State private var isPro = false
    @State private var statusMessage = ""

    private let privacyURL = URL(
        string: "https://github.com/shrikantmela-cell/AuPiDoX/blob/main/AppStoreSubmission/PRIVACY_POLICY.md"
    )
    private let termsURL = URL(
        string: "https://github.com/shrikantmela-cell/AuPiDoX/blob/main/README.md"
    )

    public init(storeManager: StoreKitManager) {
        self.storeManager = storeManager
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard
                freeCorePromiseCard
                productsSection
                restoreAndLegalFooter
            }
            .padding()
        }
        .navigationTitle("AuPiDoX Pro")
        .task {
            products = (try? await storeManager.loadProducts()) ?? []
            isPro = await storeManager.currentEntitlement.isPro
        }
    }

    private var headerCard: some View {
        HStack(spacing: 12) {
            Image("AuPiDoXLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text("AuPiDoX Pro")
                    .font(.title3.bold())
                    .foregroundStyle(MiTheme.royalNavy)
                Text(isPro ? "Active Pro Supporter" : "Ethical upgrades—core notes stay free forever.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("paywallHeader")
    }

    private var freeCorePromiseCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Included Free Forever")
                .font(.subheadline.bold())
            Text("Unlimited local notes, checklists, Secret Vault, Dual-Boundary Search, In-Note Find, and exports.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MiTheme.warmCream)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var productsSection: some View {
        VStack(spacing: 10) {
            if products.isEmpty {
                Text("Localized StoreKit products load automatically in Xcode / App Store.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(products) { product in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(product.displayName).font(.subheadline.weight(.semibold))
                            Text(product.subscriptionPeriodLabel.map { "Auto-renewing \($0)" } ?? "One-time purchase")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(product.displayPrice) {
                            Task { await purchase(product.id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MiTheme.royalNavy)
                        .accessibilityLabel("Purchase \(product.displayName) \(product.displayPrice)")
                    }
                    .padding()
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private var restoreAndLegalFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Restore Purchases") {
                Task { await restore() }
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Restore Purchases")

            if !statusMessage.isEmpty {
                Text(statusMessage).font(.caption).foregroundStyle(.secondary)
            }

            Text("Subscriptions auto-renew unless cancelled at least 24 hours before the current period ends.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 16) {
                if let privacyURL {
                    Link("Privacy Policy", destination: privacyURL)
                        .accessibilityLabel("Privacy Policy")
                }
                if let termsURL {
                    Link("Terms of Use", destination: termsURL)
                        .accessibilityLabel("Terms of Use")
                }
            }
            .font(.caption)
        }
    }

    private func purchase(_ productID: String) async {
        do {
            let state = try await storeManager.purchase(productID)
            isPro = state.isPro
            statusMessage = "Thank you for supporting AuPiDoX!"
        } catch {
            statusMessage = "Purchase did not complete."
        }
    }

    private func restore() async {
        do {
            let state = try await storeManager.restorePurchases()
            isPro = state.isPro
            statusMessage = state.isPro ? "Pro restored." : "No active purchases found."
        } catch {
            statusMessage = "Unable to restore purchases right now."
        }
    }
}
