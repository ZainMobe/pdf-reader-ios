import SwiftUI
import RevenueCat

/// Subscription paywall. Loads packages from RevenueCat's current offering,
/// renders live localized prices, surfaces free-trial offers per package,
/// runs purchases through RevenueCat, and dismisses when the Pro
/// entitlement becomes active.
struct PaywallView: View {
    var source: AnalyticsSource = .unknown
    @Environment(\.dismiss) private var dismiss
    @State private var trigger = FreeTier.lastBlocked?.rawValue
    @State private var openedAt = Date()
    @State private var didPurchase = false
    @State private var lastFailure: String?
    @State private var selectedTier: SubscriptionTier = .yearly
    @State private var packages: [Package] = []
    @State private var eligibility: [String: IntroEligibilityStatus] = [:]
    @State private var isPurchasing = false
    @State private var purchaseError: String?
    @State private var loadAttempted = false
    @State private var showingCelebration = false
    /// Set only by a purchase that started a free trial, so the celebration
    /// copy after Restore never claims a trial just began.
    @State private var celebratesTrial = false
    @State private var restoreMessage: String?
    @State private var rewardUnlockedMessage: String?
    private let rewarded = RewardedAdController.shared

    private let features: [(systemImage: String, title: String, subtitle: String)] = [
        ("sparkles", "On-device AI", "Summarize, chat, translate — on-device first."),
        ("pencil.and.outline", "Full editor", "Edit text, images, pages, redact, and fill forms."),
        ("signature", "Unlimited signing", "Sign anywhere with your saved signatures."),
        ("icloud", "Cloud sync", "iCloud, Dropbox, Drive, OneDrive — coming soon."),
        ("nosign", "No ads", "A clean, distraction-free app."),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DesignSystem.Spacing.xl) {
                    hero
                    featureList
                    tierPicker
                    cta
                    rewardedUnlock
                    fineprint
                }
                .padding(DesignSystem.Spacing.l)
            }
            .navigationTitle("PDF AI Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
            .task { await loadOfferings() }
            .trackScreen(.paywall)
            .onAppear {
                openedAt = Date()
                AppAnalytics.log(.paywallViewed, [.source: source.rawValue, .trigger: trigger ?? "none"])
            }
            .onDisappear {
                AppAnalytics.log(.paywallClosed, [
                    .source: source.rawValue,
                    .trigger: trigger ?? "none",
                    .seconds: AppAnalytics.seconds(since: openedAt),
                    .purchased: didPurchase,
                    .plan: planName(selectedTier),
                    .errorType: lastFailure,
                ])
            }
            .onChange(of: selectedTier) { _, tier in
                AppAnalytics.log(.paywallPlanSelected, [.plan: planName(tier)])
            }
            .sensoryFeedback(.selection, trigger: selectedTier)
            .alert(
                "Purchase failed",
                isPresented: Binding(
                    get: { purchaseError != nil },
                    set: { if !$0 { purchaseError = nil } }
                )
            ) {
                Button("OK") { purchaseError = nil }
            } message: {
                Text(purchaseError ?? "")
            }
            .alert(
                "Unlocked",
                isPresented: Binding(
                    get: { rewardUnlockedMessage != nil },
                    set: { if !$0 { rewardUnlockedMessage = nil } }
                )
            ) {
                Button("OK") {
                    rewardUnlockedMessage = nil
                    dismiss()
                }
            } message: {
                Text(rewardUnlockedMessage ?? "")
            }
            .alert(
                "Restore Purchases",
                isPresented: Binding(
                    get: { restoreMessage != nil },
                    set: { if !$0 { restoreMessage = nil } }
                )
            ) {
                Button("OK") { restoreMessage = nil }
            } message: {
                Text(restoreMessage ?? "")
            }
            .fullScreenCover(isPresented: $showingCelebration) {
                CelebrationView(
                    title: "You're Pro!",
                    subtitle: celebrationSubtitle
                ) {
                    Haptics.success()
                    showingCelebration = false
                    dismiss()
                }
            }
        }
    }

    private var celebrationSubtitle: String {
        if celebratesTrial {
            return "Your free trial just started.\nEvery Pro feature is unlocked."
        }
        return "Every Pro feature is now unlocked.\nThank you for supporting PDF AI."
    }

    /// True when the offering loaded but none of its products match the
    /// identifiers this paywall knows about — the CTA would otherwise stay
    /// disabled with no explanation.
    private var noMatchingProducts: Bool {
        !packages.isEmpty && SubscriptionTier.all.allSatisfy { packageFor($0) == nil }
    }

    private var hero: some View {
        VStack(spacing: DesignSystem.Spacing.s) {
            Image(systemName: "sparkles")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text("Unlock Pro")
                .font(.largeTitle.weight(.bold))
            Text("Every Pro feature. Private by default. One subscription.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let message = FreeTier.paywallMessage {
                Text(message)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.tint)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DesignSystem.Spacing.m)
                    .padding(.vertical, DesignSystem.Spacing.s)
                    .background(Capsule().fill(.tint.opacity(0.12)))
            }
        }
        .padding(.top, DesignSystem.Spacing.l)
        .onDisappear { FreeTier.lastBlocked = nil }
    }

    private var featureList: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
            ForEach(features, id: \.title) { feature in
                HStack(alignment: .top, spacing: DesignSystem.Spacing.m) {
                    Image(systemName: feature.systemImage)
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                        Text(feature.title).font(.headline)
                        Text(feature.subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Feature that sent the person here after its free uses ran out.
    private var blockedFeature: ProFeature? {
        trigger.flatMap(ProFeature.init(rawValue:))
    }

    /// "Watch a short ad for 1 more use today". Opt-in only, offered just when
    /// a specific free-tier limit was hit, and granted only from the SDK's
    /// reward callback.
    @ViewBuilder
    private var rewardedUnlock: some View {
        if let feature = blockedFeature, FreeTier.isEnabled, AdsManager.shared.adsActive {
            VStack(spacing: DesignSystem.Spacing.xs) {
                Text("or")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !AdRewards.canEarnMore {
                    Text("You've used today's ad unlocks. They reset at midnight.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    switch rewarded.status {
                    case .unavailable:
                        Button("No ad available right now. Try again") {
                            rewarded.load()
                        }
                        .font(.footnote.weight(.medium))
                    case .ready:
                        Button {
                            Haptics.impact(.light)
                            rewarded.show(trigger: trigger) { earned in
                                guard earned else {
                                    // Closed early or failed: nothing granted.
                                    rewarded.load()
                                    return
                                }
                                EntitlementStore.shared.grantRewardedUse(feature)
                                Haptics.success()
                                rewardUnlockedMessage = "You have 1 more \(feature.singularName) today. Try it again now."
                            }
                        } label: {
                            Label("Watch a short ad for 1 more \(feature.singularName)", systemImage: "play.rectangle")
                                .font(.footnote.weight(.medium))
                        }
                    case .idle, .loading:
                        HStack(spacing: DesignSystem.Spacing.s) {
                            ProgressView().controlSize(.small)
                            Text("Loading ad…").font(.footnote)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .task { rewarded.load() }
        }
    }

    private var tierPicker: some View {
        VStack(spacing: DesignSystem.Spacing.m) {
            ForEach(SubscriptionTier.all) { tier in
                tierCard(tier)
            }
        }
    }

    private func billingDescription(for tier: SubscriptionTier) -> String {
        guard tier == .yearly,
              let monthly = packageFor(.monthly)?.storeProduct.price,
              let yearly = packageFor(.yearly)?.storeProduct.price,
              monthly > 0
        else { return tier.billingDescription }
        let fullYear = monthly * 12
        guard yearly < fullYear else { return "Billed yearly" }
        let fraction = NSDecimalNumber(decimal: (fullYear - yearly) / fullYear).doubleValue
        let percent = Int((fraction * 100).rounded(.down))
        return percent > 0 ? "Save \(percent)% · Billed yearly" : "Billed yearly"
    }

    private func tierCard(_ tier: SubscriptionTier) -> some View {
        let isSelected = selectedTier == tier
        let package = packageFor(tier)
        let priceText = package?.storeProduct.localizedPriceString ?? tier.priceText
        let trial = trialDescription(for: tier)
        return Button {
            selectedTier = tier
        } label: {
            HStack(spacing: DesignSystem.Spacing.m) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                    HStack(spacing: DesignSystem.Spacing.s) {
                        Text(tier.displayName).font(.headline)
                        if tier.isPopular {
                            Text("MOST POPULAR")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, DesignSystem.Spacing.s)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.green))
                                .foregroundStyle(.white)
                        }
                    }
                    Text(billingDescription(for: tier)).font(.caption).foregroundStyle(.secondary)
                    if let trial {
                        Label(trial, systemImage: "gift")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
                Spacer(minLength: DesignSystem.Spacing.m)
                Text(priceText).font(.headline)
            }
            .padding(DesignSystem.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .compatGlass(.rect(DesignSystem.Radius.medium))
            .overlay(
                RoundedRectangle(cornerRadius: DesignSystem.Radius.medium)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
    }

    private var cta: some View {
        VStack(spacing: DesignSystem.Spacing.s) {
            Button {
                Task { await purchase() }
            } label: {
                Group {
                    if isPurchasing {
                        ProgressView()
                    } else {
                        Text(ctaTitle)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, DesignSystem.Spacing.s)
            }
            .compatGlassButtonStyle(prominent: true)
            .disabled(isPurchasing || packageFor(selectedTier) == nil)
            Text(ctaCaption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if packages.isEmpty || noMatchingProducts {
                if loadAttempted {
                    VStack(spacing: DesignSystem.Spacing.xs) {
                        Text("Couldn't load subscriptions. Check your connection and try again.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Retry") {
                            Task { await loadOfferings() }
                        }
                        .font(.caption.weight(.medium))
                    }
                } else {
                    Text("Loading subscriptions…")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var fineprint: some View {
        HStack(spacing: DesignSystem.Spacing.l) {
            Button("Restore Purchases") {
                Task { await restore() }
            }
            Link("Terms", destination: URL(string: "https://propdfeditor.online/terms.html")!)
            Link("Privacy", destination: URL(string: "https://propdfeditor.online/privacy.html")!)
        }
        .font(.footnote)
        .padding(.top, DesignSystem.Spacing.m)
    }

    // MARK: - Trial helpers

    private var ctaTitle: String {
        trialDescription(for: selectedTier) != nil ? "Start Free Trial" : "Subscribe"
    }

    private var ctaCaption: String {
        guard let package = packageFor(selectedTier) else { return "" }
        let price = package.storeProduct.localizedPriceString
        if let trial = trialDescription(for: selectedTier) {
            return "\(trial), then \(price) \(periodSuffix(selectedTier))"
        }
        return "\(price) \(periodSuffix(selectedTier))"
    }

    private func periodSuffix(_ tier: SubscriptionTier) -> String {
        switch tier.id {
        case SubscriptionTier.monthly.id: "per month"
        case SubscriptionTier.yearly.id: "per year"
        case SubscriptionTier.lifetime.id: "one-time"
        default: ""
        }
    }

    /// Returns a human-readable trial duration string (e.g. "3-day free trial")
    /// when the tier has an intro free-trial offer and the user is eligible
    /// for it. Returns nil for tiers without a trial or for users who've
    /// already used the trial.
    private func trialDescription(for tier: SubscriptionTier) -> String? {
        guard
            let package = packageFor(tier),
            let intro = package.storeProduct.introductoryDiscount,
            intro.paymentMode == .freeTrial
        else { return nil }

        // Hide trial badges for users we know are ineligible. `unknown` and
        // `noIntroOfferExists` map to "don't show" too. `eligible` shows it.
        let status = eligibility[package.storeProduct.productIdentifier]
        guard status == .eligible || status == nil else { return nil }

        return "\(intro.subscriptionPeriod.value)-\(periodUnitName(intro.subscriptionPeriod)) free trial"
    }

    private func periodUnitName(_ period: SubscriptionPeriod) -> String {
        let plural = period.value != 1
        switch period.unit {
        case .day: return plural ? "days" : "day"
        case .week: return plural ? "weeks" : "week"
        case .month: return plural ? "months" : "month"
        case .year: return plural ? "years" : "year"
        }
    }

    // MARK: - RevenueCat

    private func packageFor(_ tier: SubscriptionTier) -> Package? {
        packages.first { $0.storeProduct.productIdentifier == tier.id }
    }

    private func loadOfferings() async {
        // `Purchases.shared` traps when the SDK was never configured (missing
        // or placeholder API key). Show the "couldn't load" state instead.
        guard Purchases.isConfigured else {
            loadAttempted = true
            AppAnalytics.log(.paywallLoadFailed, [.source: source.rawValue, .errorType: "not_configured"])
            return
        }
        do {
            let offerings = try await Purchases.shared.offerings()
            let current = offerings.current
            let order = [SubscriptionTier.monthly.id, SubscriptionTier.yearly.id, SubscriptionTier.lifetime.id]
            let sorted = (current?.availablePackages ?? []).sorted { lhs, rhs in
                let lhsIndex = order.firstIndex(of: lhs.storeProduct.productIdentifier) ?? Int.max
                let rhsIndex = order.firstIndex(of: rhs.storeProduct.productIdentifier) ?? Int.max
                return lhsIndex < rhsIndex
            }
            packages = sorted
            if sorted.isEmpty {
                AppAnalytics.log(.paywallLoadFailed, [.source: source.rawValue, .errorType: "no_packages"])
            }

            // Subscriptions only — lifetime can't have an intro offer.
            let subscriptionIDs = sorted
                .map(\.storeProduct.productIdentifier)
                .filter { $0 != SubscriptionTier.lifetime.id }
            if !subscriptionIDs.isEmpty {
                let result = await Purchases.shared
                    .checkTrialOrIntroDiscountEligibility(productIdentifiers: subscriptionIDs)
                eligibility = result.mapValues(\.status)
            }
        } catch {
            AppAnalytics.log(.paywallLoadFailed, [.source: source.rawValue, .errorType: AppAnalytics.errorLabel(error)])
        }
        loadAttempted = true
    }

    private func purchase() async {
        guard Purchases.isConfigured, let package = packageFor(selectedTier) else { return }
        Haptics.impact(.medium)
        isPurchasing = true
        defer { isPurchasing = false }
        let startsTrial = trialDescription(for: selectedTier) != nil
        let plan = planName(selectedTier)
        let purchaseParams: [AnalyticsParam: Any?] = [
            .plan: plan,
            .hasTrial: startsTrial,
            .source: source.rawValue,
            .trigger: trigger ?? "none",
        ]
        AppAnalytics.log(.purchaseStarted, purchaseParams)
        do {
            let result = try await Purchases.shared.purchase(package: package)
            if result.userCancelled {
                AppAnalytics.log(.purchaseCancelled, purchaseParams)
                return
            }
            await EntitlementStore.shared.refresh()
            if EntitlementStore.shared.isPro {
                var completed = purchaseParams
                completed[.revenue] = startsTrial ? 0 : NSDecimalNumber(decimal: package.storeProduct.price).doubleValue
                completed[.currency] = package.storeProduct.currencyCode
                AppAnalytics.log(.purchaseCompleted, completed)
                didPurchase = true
                celebratesTrial = startsTrial
                Haptics.success()
                showingCelebration = true
            } else {
                lastFailure = "entitlement_inactive"
                AppAnalytics.log(.purchaseFailed, purchaseParams.merging([.errorType: "entitlement_inactive"]) { $1 })
                // Charged but the entitlement isn't active: almost always a
                // product-to-entitlement mapping problem in the dashboard.
                // Say so instead of silently leaving the paywall up.
                Haptics.error()
                purchaseError = "Your purchase went through, but Pro isn't active yet. Try Restore Purchases in a moment, or contact support if it persists."
            }
        } catch {
            lastFailure = AppAnalytics.errorLabel(error)
            AppAnalytics.log(.purchaseFailed, purchaseParams.merging([.errorType: lastFailure]) { $1 })
            Haptics.error()
            purchaseError = error.localizedDescription
        }
    }

    private func planName(_ tier: SubscriptionTier) -> String {
        AnalyticsUserProperties.planName(for: tier.id, isPro: true)
    }

    private func restore() async {
        guard Purchases.isConfigured else {
            restoreMessage = "Purchases aren't available right now. Please try again later."
            return
        }
        do {
            _ = try await Purchases.shared.restorePurchases()
            await EntitlementStore.shared.refresh()
            AppAnalytics.log(.restoreCompleted, [.success: EntitlementStore.shared.isPro, .source: source.rawValue])
            if EntitlementStore.shared.isPro {
                didPurchase = true
                celebratesTrial = false
                Haptics.success()
                showingCelebration = true
            } else {
                restoreMessage = "No previous purchases were found for this Apple Account."
            }
        } catch {
            AppAnalytics.log(.restoreCompleted, [.success: false, .errorType: AppAnalytics.errorLabel(error)])
            Haptics.error()
            restoreMessage = error.localizedDescription
        }
    }
}

#Preview {
    PaywallView()
}
