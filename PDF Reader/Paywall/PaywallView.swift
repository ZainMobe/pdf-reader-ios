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

    private struct Feature: Identifiable {
        let systemImage: String
        let tint: Color
        let title: LocalizedStringKey
        let subtitle: LocalizedStringKey
        var id: String { systemImage }
    }

    private var features: [Feature] {
        allFeatures.filter { AdsConfig.isEnabled || $0.systemImage != "nosign" }
    }

    private let allFeatures: [Feature] = [
        Feature(systemImage: "sparkles", tint: .purple, title: "Unlimited AI", subtitle: "Summarize, chat, translate and extract from any PDF."),
        Feature(systemImage: "wrench.and.screwdriver.fill", tint: .orange, title: "Every PDF tool", subtitle: "Merge, split, compress, convert, protect and more."),
        Feature(systemImage: "pencil.and.outline", tint: .blue, title: "Full editor", subtitle: "Edit text, images, pages, redact, and fill forms."),
        Feature(systemImage: "signature", tint: .indigo, title: "Unlimited signing", subtitle: "Sign anywhere with your saved signatures."),
        Feature(systemImage: "nosign", tint: .green, title: "No ads", subtitle: "A clean, distraction-free app."),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DesignSystem.Spacing.xl) {
                    hero
                    featureList
                    tierPicker
                    rewardedUnlock
                }
                .padding(.horizontal, DesignSystem.Spacing.l)
                .padding(.bottom, DesignSystem.Spacing.l)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                purchasePanel
            }
            .navigationTitle("PDF Editor Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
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
                    title: String(localized: "You're Pro!"),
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
            return String(localized: "Your free trial just started.\nEvery Pro feature is unlocked.")
        }
        return String(localized: "Every Pro feature is now unlocked.\nThank you for supporting PDF Editor.")
    }

    /// True when the offering loaded but none of its products match the
    /// identifiers this paywall knows about — the CTA would otherwise stay
    /// disabled with no explanation.
    private var noMatchingProducts: Bool {
        !packages.isEmpty && SubscriptionTier.all.allSatisfy { packageFor($0) == nil }
    }

    private var hero: some View {
        VStack(spacing: DesignSystem.Spacing.m) {
            Image(systemName: "crown.fill")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(
                    LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                )
                .shadow(color: .orange.opacity(0.35), radius: 18, y: 8)
                .accessibilityHidden(true)
            VStack(spacing: DesignSystem.Spacing.xs) {
                Text("Unlock PDF Editor Pro")
                    .font(.title.weight(.bold))
                    .multilineTextAlignment(.center)
                Text("Everything you need for PDFs, in one plan.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let message = FreeTier.paywallMessage {
                Label(message, systemImage: "lock.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DesignSystem.Spacing.m)
                    .padding(.vertical, DesignSystem.Spacing.s)
                    .background(Capsule().fill(Color.brand.opacity(0.12)))
            }
        }
        .padding(.top, DesignSystem.Spacing.s)
        .onDisappear { FreeTier.lastBlocked = nil }
    }

    private var featureList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(features.enumerated()), id: \.element.id) { index, feature in
                HStack(spacing: DesignSystem.Spacing.m) {
                    IconTile(systemImage: feature.systemImage, tint: feature.tint, size: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(feature.title)
                            .font(.subheadline.weight(.semibold))
                        Text(feature.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
                if index < features.count - 1 {
                    Divider().padding(.leading, 62)
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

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
                        .transition(.opacity)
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
                                rewardUnlockedMessage = feature.rewardGranted
                            }
                        } label: {
                            Label(feature.rewardOffer, systemImage: "play.rectangle")
                                .font(.footnote.weight(.medium))
                        }
                        .transition(DesignSystem.Motion.stateTransition)
                    case .idle, .loading:
                        HStack(spacing: DesignSystem.Spacing.s) {
                            ProgressView().controlSize(.small)
                            Text("Loading ad…").font(.footnote)
                        }
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .motion(DesignSystem.Motion.content, value: rewarded.status)
            .task { rewarded.load() }
        }
    }

    private var tierPicker: some View {
        VStack(spacing: DesignSystem.Spacing.m) {
            ForEach(SubscriptionTier.all) { tier in
                tierCard(tier)
            }
        }
        .motion(DesignSystem.Motion.content, value: offerFingerprint)
    }

    private var offerFingerprint: [String] {
        SubscriptionTier.all.map { tier in
            [
                packageFor(tier)?.storeProduct.localizedPriceString ?? "",
                trialDescription(for: tier) ?? "",
                billingDescription(for: tier),
            ].joined(separator: "|")
        }
    }

    private func billingDescription(for tier: SubscriptionTier) -> String {
        guard tier == .yearly,
              let monthly = packageFor(.monthly)?.storeProduct.price,
              let yearly = packageFor(.yearly)?.storeProduct.price,
              monthly > 0
        else { return String(localized: String.LocalizationValue(tier.billingDescription)) }
        let fullYear = monthly * 12
        guard yearly < fullYear else { return String(localized: "Billed yearly") }
        let fraction = NSDecimalNumber(decimal: (fullYear - yearly) / fullYear).doubleValue
        let percent = Int((fraction * 100).rounded(.down))
        guard percent > 0 else { return String(localized: "Billed yearly") }
        let saving = (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)))
        return String(localized: "Save \(saving) · Billed yearly")
    }

    private func tierCard(_ tier: SubscriptionTier) -> some View {
        let isSelected = selectedTier == tier
        let package = packageFor(tier)
        let priceText = package?.storeProduct.localizedPriceString ?? tier.priceText
        let perMonth = tier == .yearly ? package?.storeProduct.localizedPricePerMonth : nil
        let trial = trialDescription(for: tier)
        return Button {
            withMotion(DesignSystem.Motion.selection) { selectedTier = tier }
        } label: {
            HStack(spacing: DesignSystem.Spacing.m) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: DesignSystem.Spacing.s) {
                        Text(LocalizedStringKey(tier.displayName))
                            .font(.headline)
                        if tier.isPopular {
                            Text("MOST POPULAR")
                                .font(.caption2.weight(.heavy))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.brandFill))
                                .foregroundStyle(.white)
                        }
                    }
                    Text(billingDescription(for: tier))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .numericTransition()
                    if let trial {
                        Label(trial, systemImage: "gift.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                            .transition(DesignSystem.Motion.itemTransition)
                    }
                }
                Spacer(minLength: DesignSystem.Spacing.s)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(priceText)
                        .font(.headline)
                        .monospacedDigit()
                        .numericTransition()
                    if let perMonth {
                        Text("\(perMonth)/mo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .numericTransition()
                            .transition(.opacity)
                    }
                }
            }
            .padding(DesignSystem.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isSelected ? Color.brand.opacity(0.08) : Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(isSelected ? Color.brand : Color.primary.opacity(0.06), lineWidth: isSelected ? 2 : 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .motion(DesignSystem.Motion.selection, value: isSelected)
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var purchasePanel: some View {
        VStack(spacing: DesignSystem.Spacing.s) {
            Button {
                Task { await purchase() }
            } label: {
                Group {
                    if isPurchasing {
                        ProgressView().tint(.white)
                            .transition(DesignSystem.Motion.transition(.scale(scale: 0.6).combined(with: .opacity)))
                    } else {
                        Text(LocalizedStringKey(ctaTitle))
                            .contentTransition(.opacity)
                            .transition(.opacity)
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(
                    Capsule().fill(canPurchase ? AnyShapeStyle(Color.brandFill.gradient) : AnyShapeStyle(Color.gray.opacity(0.45)))
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.pressable)
            .disabled(!canPurchase)
            if !ctaCaption.isEmpty {
                Text(ctaCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .numericTransition()
                    .transition(.opacity)
            }
            if packages.isEmpty || noMatchingProducts {
                if loadAttempted {
                    HStack(spacing: DesignSystem.Spacing.xs) {
                        Text("Couldn't load subscriptions.")
                            .foregroundStyle(.secondary)
                        Button("Retry") {
                            Task { await loadOfferings() }
                        }
                        .fontWeight(.semibold)
                    }
                    .font(.caption)
                    .transition(.opacity)
                } else {
                    Text("Loading subscriptions…")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
            }
            fineprint
        }
        .motion(DesignSystem.Motion.content, value: selectedTier)
        .motion(DesignSystem.Motion.content, value: isPurchasing)
        .motion(DesignSystem.Motion.content, value: loadAttempted)
        .motion(DesignSystem.Motion.content, value: offerFingerprint)
        .padding(.horizontal, DesignSystem.Spacing.l)
        .padding(.top, DesignSystem.Spacing.m)
        .padding(.bottom, DesignSystem.Spacing.xs)
        .background(.bar)
    }

    private var canPurchase: Bool {
        !isPurchasing && packageFor(selectedTier) != nil
    }

    private var fineprint: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            Button("Restore Purchases") {
                Task { await restore() }
            }
            Text("·").foregroundStyle(.tertiary)
            Link("Terms", destination: URL(string: "https://propdfeditor.online/terms.html")!)
            Text("·").foregroundStyle(.tertiary)
            Link("Privacy", destination: URL(string: "https://propdfeditor.online/privacy.html")!)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .tint(.secondary)
    }

    private var ctaTitle: String {
        if trialDescription(for: selectedTier) != nil { return "Start Free Trial" }
        return selectedTier == .lifetime ? "Buy Once, Own Forever" : "Subscribe"
    }

    private var ctaCaption: String {
        guard let package = packageFor(selectedTier) else { return "" }
        let price = package.storeProduct.localizedPriceString
        let trial = trialDescription(for: selectedTier)
        switch selectedTier.id {
        case SubscriptionTier.monthly.id:
            if let trial { return String(localized: "\(trial), then \(price) per month. Cancel anytime.") }
            return String(localized: "\(price) per month. Cancel anytime.")
        case SubscriptionTier.yearly.id:
            if let trial { return String(localized: "\(trial), then \(price) per year. Cancel anytime.") }
            return String(localized: "\(price) per year. Cancel anytime.")
        case SubscriptionTier.lifetime.id:
            return String(localized: "\(price) once. No subscription.")
        default:
            return price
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

        let count = intro.subscriptionPeriod.value
        switch intro.subscriptionPeriod.unit {
        case .day: return String(localized: "\(count)-day free trial")
        case .week: return String(localized: "\(count)-week free trial")
        case .month: return String(localized: "\(count)-month free trial")
        case .year: return String(localized: "\(count)-year free trial")
        }
    }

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
