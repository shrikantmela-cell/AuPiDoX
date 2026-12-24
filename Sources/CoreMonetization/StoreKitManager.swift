import Foundation
#if canImport(StoreKit)
import StoreKit
#endif

/// Canonical StoreKit 2 product IDs matching `Sources/Resources/StoreKitConfig.storekit`.
public enum MiVaultProductID: String, CaseIterable, Sendable {
    case proMonthly = "com.mivaultnotes.pro.monthly"
    case proAnnual = "com.mivaultnotes.pro.annual"
    case proLifetime = "com.mivaultnotes.pro.lifetime"
}

public struct ProEntitlement: Sendable, Equatable {
    public let isPro: Bool
    public let activeProductIDs: Set<String>
    public let verifiedAt: Date?

    public init(isPro: Bool, activeProductIDs: Set<String> = [], verifiedAt: Date? = nil) {
        self.isPro = isPro
        self.activeProductIDs = activeProductIDs
        self.verifiedAt = verifiedAt
    }

    public static let free = ProEntitlement(isPro: false)
}

public struct StoreProductInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let displayPrice: String
    public let subscriptionPeriodLabel: String?

    public init(id: String, displayName: String, displayPrice: String, subscriptionPeriodLabel: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.displayPrice = displayPrice
        self.subscriptionPeriodLabel = subscriptionPeriodLabel
    }
}

/// Ethical "Love-First" feature gating: core local notes, Vault, search, and exports are ALWAYS free.
public enum FeatureCapability: Sendable {
    case localNotesAndTasks
    case secretVaultAndSearch
    case inNoteFind
    case markdownAndBackupExport
    case e2eeMultiDeviceSync
    case unlimitedVersionHistory
    case proThemesAndPDF
    case advancedAIAndBYOK
}

public struct FeatureGatePolicy: Sendable {
    public init() {}

    public func isAllowed(_ capability: FeatureCapability, entitlement: ProEntitlement) -> Bool {
        switch capability {
        case .localNotesAndTasks, .secretVaultAndSearch, .inNoteFind, .markdownAndBackupExport:
            return true
        case .e2eeMultiDeviceSync, .unlimitedVersionHistory, .proThemesAndPDF, .advancedAIAndBYOK:
            return entitlement.isPro
        }
    }
}

public protocol MonetizationManaging: Sendable {
    func loadProducts() async throws -> [StoreProductInfo]
    func purchase(_ productID: String) async throws -> ProEntitlement
    func restorePurchases() async throws -> ProEntitlement
    var currentEntitlement: ProEntitlement { get async }
}

public enum MonetizationError: Error, Equatable, Sendable {
    case productNotFound(String)
    case unverifiedTransaction
    case userCancelled
    case purchasePending
    case storeUnavailable
}

public actor StoreKitManager: MonetizationManaging {
    private var entitlement: ProEntitlement = .free
    private let knownIDs = Set(MiVaultProductID.allCases.map(\.rawValue))
    private var updatesTask: Task<Void, Never>?

    public init() {}

    public var currentEntitlement: ProEntitlement {
        entitlement
    }

    /// Starts observing StoreKit 2 `Transaction.updates` for renewals, refunds, and Ask-to-Buy.
    public func startTransactionListener() {
        #if canImport(StoreKit)
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await verification in Transaction.updates {
                guard let self else { return }
                if case .verified(let transaction) = verification {
                    await transaction.finish()
                    _ = try? await self.syncCurrentEntitlements()
                }
            }
        }
        #endif
    }

    public func stopTransactionListener() {
        updatesTask?.cancel()
        updatesTask = nil
    }

    public func syncCurrentEntitlements() async throws -> ProEntitlement {
        #if canImport(StoreKit)
        var active = Set<String>()
        for await verification in Transaction.currentEntitlements {
            if case .verified(let transaction) = verification, transaction.revocationDate == nil {
                active.insert(transaction.productID)
            }
        }
        return applyVerifiedEntitlements(active)
        #else
        return entitlement
        #endif
    }

    public func applyVerifiedEntitlements(_ productIDs: Set<String>, now: Date = Date()) -> ProEntitlement {
        let filtered = productIDs.intersection(knownIDs)
        let next = ProEntitlement(isPro: !filtered.isEmpty, activeProductIDs: filtered, verifiedAt: now)
        entitlement = next
        return next
    }

    public func loadProducts() async throws -> [StoreProductInfo] {
        #if canImport(StoreKit)
        let products = try await Product.products(for: Array(knownIDs))
        return products.map {
            StoreProductInfo(
                id: $0.id,
                displayName: $0.displayName,
                displayPrice: $0.displayPrice,
                subscriptionPeriodLabel: $0.subscription?.subscriptionPeriod.unit.debugDescription
            )
        }
        #else
        return [
            StoreProductInfo(
                id: MiVaultProductID.proMonthly.rawValue,
                displayName: "Pro Monthly",
                displayPrice: "$2.99",
                subscriptionPeriodLabel: "month"
            ),
            StoreProductInfo(
                id: MiVaultProductID.proAnnual.rawValue,
                displayName: "Pro Annual",
                displayPrice: "$24.99",
                subscriptionPeriodLabel: "year"
            ),
            StoreProductInfo(
                id: MiVaultProductID.proLifetime.rawValue,
                displayName: "Pro Lifetime",
                displayPrice: "$49.99",
                subscriptionPeriodLabel: nil
            )
        ]
        #endif
    }

    public func purchase(_ productID: String) async throws -> ProEntitlement {
        guard knownIDs.contains(productID) else {
            throw MonetizationError.productNotFound(productID)
        }
        #if canImport(StoreKit)
        let products = try await Product.products(for: [productID])
        guard let product = products.first else {
            throw MonetizationError.productNotFound(productID)
        }
        switch try await product.purchase() {
        case .success(let verification):
            guard case .verified(let transaction) = verification else {
                throw MonetizationError.unverifiedTransaction
            }
            await transaction.finish()
            var ids = entitlement.activeProductIDs
            ids.insert(transaction.productID)
            return applyVerifiedEntitlements(ids)
        case .pending:
            throw MonetizationError.purchasePending
        case .userCancelled:
            throw MonetizationError.userCancelled
        @unknown default:
            throw MonetizationError.storeUnavailable
        }
        #else
        throw MonetizationError.storeUnavailable
        #endif
    }

    public func restorePurchases() async throws -> ProEntitlement {
        #if canImport(StoreKit)
        try await AppStore.sync()
        var active = Set<String>()
        for await verification in Transaction.currentEntitlements {
            if case .verified(let transaction) = verification, transaction.revocationDate == nil {
                active.insert(transaction.productID)
            }
        }
        return applyVerifiedEntitlements(active)
        #else
        throw MonetizationError.storeUnavailable
        #endif
    }
}
