import Foundation
import RevenueCat

/// Tracks the user's Pro entitlement via RevenueCat.
///
/// RevenueCat is the single source of truth: `Purchases.shared` handles
/// StoreKit transactions, syncs entitlements across devices, and pushes
/// updates through `PurchasesDelegate`. We mirror the active state here so
/// SwiftUI views can observe it.
@MainActor
@Observable
final class EntitlementStore {
    static let shared = EntitlementStore()

    /// Mirrors the last known entitlement so Pro users don't see free-tier
    /// chrome (upgrade banner, "(Pro)" suffixes) for the second or two it
    /// takes RevenueCat to answer on a cold launch. The copy lives in the
    /// Keychain with an expiry and only seeds the launch state; RevenueCat
    /// replaces it as soon as `refresh()` completes, and a failed refresh
    /// never extends it.
    private static let cacheAccount = "entitlements.pro"
    private static let legacyCachedProKey = "entitlements.isPro.cached"
    private static let unknownExpiryInterval: TimeInterval = 3 * 24 * 60 * 60

    private(set) var isPro: Bool
    private(set) var activeProductID: String?
    private(set) var activeStore: Store?

    var canManageSubscription: Bool {
        isPro && activeStore == .appStore && activeProductID != nil && activeProductID != SubscriptionTier.lifetime.id
    }

    private var hasLiveCustomerInfo = false

    /// Bumped whenever a free-tier use is consumed so views showing the
    /// remaining allowance (Settings footer, menu suffixes) re-render.
    private(set) var usageVersion = 0

    private let delegate = EntitlementStoreDelegate()

    private init() {
        UserDefaults.standard.removeObject(forKey: EntitlementStore.legacyCachedProKey)
        let cache = EntitlementStore.validCache()
        isPro = cache != nil
        activeProductID = cache?.productID
        // `Purchases.shared` traps when configure() was skipped (missing key).
        guard Purchases.isConfigured else { return }
        Purchases.shared.delegate = delegate
        Task { await refresh() }
    }

    /// Single gate for Pro functionality. Pro users always pass; free users
    /// pass while their daily allowance for `feature` lasts, and one use is
    /// consumed immediately. Use this for actions that take effect on tap.
    /// When it returns false the caller should present the paywall, which
    /// reads `FreeTier.paywallMessage` to explain the limit.
    func unlock(_ feature: ProFeature) -> Bool {
        if isPro { return true }
        if FreeTier.consume(feature) {
            usageVersion &+= 1
            logFreeUse(feature)
            return true
        }
        FreeTier.lastBlocked = feature
        AppAnalytics.log(.freeLimitReached, [.proFeature: feature.rawValue])
        return false
    }

    /// Non-consuming check. Use it to open a configuration sheet or picker,
    /// then call `recordUse` once the operation actually succeeds so a
    /// cancelled sheet or a failed run doesn't burn a free-tier allowance.
    func canUse(_ feature: ProFeature) -> Bool {
        if isPro { return true }
        if FreeTier.remaining(feature) > 0 { return true }
        FreeTier.lastBlocked = feature
        AppAnalytics.log(.freeLimitReached, [.proFeature: feature.rawValue])
        return false
    }

    /// Consumes one free-tier use after a gated action completed. No-op for
    /// Pro users.
    func recordUse(_ feature: ProFeature) {
        guard !isPro else { return }
        FreeTier.consume(feature)
        usageVersion &+= 1
        logFreeUse(feature)
    }

    private func logFreeUse(_ feature: ProFeature) {
        AppAnalytics.log(.freeUseConsumed, [
            .proFeature: feature.rawValue,
            .remaining: FreeTier.remaining(feature),
        ])
    }

    /// Pulls the latest CustomerInfo from RevenueCat and updates state.
    func refresh() async {
        guard Purchases.isConfigured else { return }
        do {
            let info = try await Purchases.shared.customerInfo()
            apply(customerInfo: info)
        } catch {
            // Network blip: RevenueCat state stays as it was, and a launch
            // state seeded from the cache lapses once the cache expires.
            guard !hasLiveCustomerInfo, isPro, Self.validCache() == nil else { return }
            isPro = false
            activeProductID = nil
            activeStore = nil
            AnalyticsUserProperties.refreshEntitlement()
        }
    }

    fileprivate func apply(customerInfo: CustomerInfo) {
        hasLiveCustomerInfo = true
        let proEntitlement = customerInfo.entitlements[RevenueCatConstants.proEntitlementID]
        let trusted = customerInfo.entitlements.verification != .failed
        isPro = trusted && proEntitlement?.isActive == true
        activeProductID = isPro ? proEntitlement?.productIdentifier : nil
        activeStore = isPro ? proEntitlement?.store : nil
        if isPro {
            let expiry = proEntitlement?.expirationDate ?? Date().addingTimeInterval(Self.unknownExpiryInterval)
            PaywallKeychain.write(EntitlementCache(productID: activeProductID, expiresAt: expiry), account: Self.cacheAccount)
        } else {
            PaywallKeychain.remove(account: Self.cacheAccount)
        }
        SubscriptionAnalytics.observe(customerInfo)
        AnalyticsUserProperties.refreshEntitlement()
    }

    private static func validCache() -> EntitlementCache? {
        guard
            let cache = PaywallKeychain.read(EntitlementCache.self, account: cacheAccount),
            cache.expiresAt > Date()
        else { return nil }
        return cache
    }
}

nonisolated struct EntitlementCache: Codable, Sendable {
    var productID: String?
    var expiresAt: Date
}

/// Forwards live entitlement updates from RevenueCat to `EntitlementStore`.
/// Kept separate so EntitlementStore can stay `@MainActor` while the
/// delegate methods stay non-isolated (RevenueCat calls them off-main).
final class EntitlementStoreDelegate: NSObject, PurchasesDelegate {
    func purchases(_ purchases: Purchases, receivedUpdated customerInfo: CustomerInfo) {
        Task { @MainActor in
            EntitlementStore.shared.apply(customerInfo: customerInfo)
        }
    }
}
