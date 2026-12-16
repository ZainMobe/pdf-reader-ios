import SwiftUI
import PDFKit
import StoreKit

/// SettingsHomeView — App preferences, subscription status, sync, and about.
struct SettingsHomeView: View {
    static let versionString: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }()

    @State private var showingPaywall = false
    @State private var showingManageSubscription = false
    private let entitlements = EntitlementStore.shared

    @AppStorage(AppSettings.defaultDisplayMode)
    private var displayModeRaw: Int = PDFDisplayMode.singlePageContinuous.rawValue

    @AppStorage(AppSettings.defaultDisplayDirection)
    private var displayDirectionRaw: Int = PDFDisplayDirection.vertical.rawValue

    @AppStorage(AppSettings.highlightColor)
    private var highlightColorRaw: String = HighlightColor.yellow.rawValue

    @AppStorage(AppSettings.aiProcessingMode)
    private var aiProcessingModeRaw: String = AIProcessingMode.automatic.rawValue

    @AppStorage(AppSettings.cloudAIConsent)
    private var cloudAIConsent = false

    @State private var analyticsEnabled = AppAnalytics.isCollectionEnabled
    @State private var privacyOptionsError: String?
    @AppStorage("ads.debug.forceEEA") private var debugForceEEA = false
    private let ads = AdsManager.shared

    private var aiFooter: String {
        guard AIEngine.isCloudConfigured else {
            return "All AI features run locally on this device using Apple's Foundation Models. Nothing leaves your device."
        }
        switch AIProcessingMode(rawValue: aiProcessingModeRaw) ?? .automatic {
        case .automatic:
            return "Uses Apple Intelligence on this device when available. Otherwise, with your permission, document text is sent to Claude (Anthropic) to generate results. It isn't used for training."
        case .onDeviceOnly:
            return "Nothing leaves your device. AI features need Apple Intelligence (iPhone 15 Pro or newer with iOS 26)."
        case .cloudOnly:
            return "Document text is sent to Claude (Anthropic) to generate results. Best quality, every language and long documents. It isn't used for training."
        }
    }

    private func rowLabel(_ title: LocalizedStringKey, _ systemImage: String, _ tint: Color) -> some View {
        Label {
            Text(title)
                .foregroundStyle(.primary)
        } icon: {
            IconTile(systemImage: systemImage, tint: tint, size: 29)
        }
    }

    @ViewBuilder
    private var subscriptionCard: some View {
        if entitlements.isPro {
            HStack(spacing: DesignSystem.Spacing.m) {
                IconTile(systemImage: "crown.fill", tint: .orange, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PDF Editor Pro")
                        .font(.headline)
                    Text("All Pro features are unlocked")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, DesignSystem.Spacing.xs)
            .accessibilityElement(children: .combine)
            .transition(DesignSystem.Motion.stateTransition)
        } else {
            Button {
                showingPaywall = true
            } label: {
                HStack(spacing: DesignSystem.Spacing.m) {
                    IconTile(systemImage: "crown.fill", tint: .orange, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Upgrade to Pro")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("Unlimited AI, tools and signing. Free trial.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, DesignSystem.Spacing.xs)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .transition(DesignSystem.Motion.stateTransition)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    subscriptionCard
                    if entitlements.isPro, let productID = entitlements.activeProductID, productID != SubscriptionTier.lifetime.id {
                        Button {
                            AppAnalytics.settingChanged("manage_subscription", "opened")
                            showingManageSubscription = true
                        } label: {
                            rowLabel("Manage Subscription", "creditcard.fill", .gray)
                        }
                    }
                } footer: {
                    if !entitlements.isPro {
                        let _ = entitlements.usageVersion
                        Text("Free plan: \(FreeTier.remaining(.aiAction)) AI actions, \(FreeTier.remaining(.tool)) Pro tools and \(FreeTier.remaining(.editing)) editing actions left today. Limits reset at midnight.")
                            .numericTransition()
                    }
                }
                Section("Documents") {
                    NavigationLink {
                        SyncStatusView()
                    } label: {
                        rowLabel("Cloud Storage", "icloud.fill", .blue)
                    }
                    NavigationLink {
                        SignatureManagerView()
                    } label: {
                        rowLabel("Manage Signatures", "signature", .indigo)
                    }
                    NavigationLink {
                        ProfileEditorView()
                    } label: {
                        rowLabel("Auto-Fill Profile", "person.text.rectangle.fill", .green)
                    }
                }
                Section("Reading") {
                    Picker(selection: $displayModeRaw) {
                        Text("Single Page").tag(PDFDisplayMode.singlePage.rawValue)
                        Text("Continuous").tag(PDFDisplayMode.singlePageContinuous.rawValue)
                        Text("Two Up").tag(PDFDisplayMode.twoUp.rawValue)
                        Text("Two Up Continuous").tag(PDFDisplayMode.twoUpContinuous.rawValue)
                    } label: {
                        rowLabel("Page Mode", "book.pages.fill", .orange)
                    }
                    Picker(selection: $displayDirectionRaw) {
                        Text("Vertical").tag(PDFDisplayDirection.vertical.rawValue)
                        Text("Horizontal").tag(PDFDisplayDirection.horizontal.rawValue)
                    } label: {
                        rowLabel("Scroll Direction", "arrow.up.arrow.down", .teal)
                    }
                    Picker(selection: $highlightColorRaw) {
                        ForEach(HighlightColor.allCases) { color in
                            HStack {
                                Circle()
                                    .fill(color.color)
                                    .frame(width: 14, height: 14)
                                Text(color.displayName)
                            }
                            .tag(color.rawValue)
                        }
                    } label: {
                        rowLabel("Highlight Color", "highlighter", .yellow)
                    }
                }
                Section {
                    if AIEngine.isCloudConfigured {
                        Picker(selection: $aiProcessingModeRaw) {
                            ForEach(AIProcessingMode.allCases) { mode in
                                Text(mode.displayName).tag(mode.rawValue)
                            }
                        } label: {
                            rowLabel("Processing", "cpu.fill", .purple)
                        }
                        Toggle(isOn: Binding(
                            get: { cloudAIConsent },
                            set: { value in
                                cloudAIConsent = value
                                AppAnalytics.settingChanged("cloud_ai_consent", value ? "on" : "off")
                            }
                        )) {
                            rowLabel("Allow Cloud AI", "cloud.fill", .brand)
                        }
                    }
                    LabeledContent {
                        Text(AIEngine.availability().backend?.displayName ?? "Unavailable")
                    } label: {
                        rowLabel("Active engine", "sparkles", .pink)
                    }
                } header: {
                    Text("AI")
                } footer: {
                    Text(aiFooter)
                        .contentTransition(.opacity)
                }
                Section {
                    Toggle(isOn: $analyticsEnabled) {
                        rowLabel("Share Usage Analytics", "chart.bar.fill", .gray)
                    }
                    if ads.isPrivacyOptionsRequired && !entitlements.isPro {
                        Button {
                            AppAnalytics.settingChanged("ad_privacy_choices", "opened")
                            Task {
                                do {
                                    try await ads.presentPrivacyOptions()
                                } catch {
                                    privacyOptionsError = "Couldn't open ad privacy choices. Try again later."
                                }
                            }
                        } label: {
                            rowLabel("Ad Privacy Choices", "hand.raised.fill", .blue)
                        }
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Anonymous usage data, such as which screens and tools are used, helps us decide what to improve next. It never includes your documents, file names or anything you type.")
                }
                Section("Spread the word") {
                    ShareLink(
                        item: AppLinks.appStore,
                        subject: Text("PDF Editor"),
                        message: Text("I use PDF Editor to scan, sign and edit PDFs on my iPhone, with on-device AI. Try it:")
                    ) {
                        rowLabel("Invite Friends", "person.2.fill", .pink)
                    }
                    .simultaneousGesture(TapGesture().onEnded {
                        AppAnalytics.log(.inviteShared, [.source: AnalyticsSource.settings.rawValue])
                        AppAnalytics.feature(.invite, source: AnalyticsSource.settings.rawValue)
                    })
                    Link(destination: AppLinks.writeReview) {
                        rowLabel("Rate PDF Editor", "star.fill", .orange)
                    }
                    .simultaneousGesture(TapGesture().onEnded {
                        AppAnalytics.log(.reviewPromptRequested, [.source: AnalyticsSource.settings.rawValue])
                    })
                }
                #if DEBUG
                if AdsConfig.isEnabled {
                Section {
                    // Same UserDefaults key AdsDebug.forceEEA reads.
                    Toggle("Test as an EEA user", isOn: $debugForceEEA)
                    Button("Reset Ad Consent") { ads.resetConsentForDebug() }
                    Button("Open Ad Inspector") { ads.presentAdInspector() }
                } header: {
                    Text("Ads (Debug build only)")
                } footer: {
                    Text("Debug builds always use Google's test ads. Reset consent, then relaunch, to see the consent message again.")
                }
                }
                #endif
                Section("About") {
                    Link(destination: URL(string: "https://propdfeditor.online/terms.html")!) {
                        rowLabel("Terms of Service", "doc.text.fill", .gray)
                    }
                    Link(destination: URL(string: "https://propdfeditor.online/privacy.html")!) {
                        rowLabel("Privacy Policy", "lock.shield.fill", .gray)
                    }
                    LabeledContent {
                        Text(Self.versionString)
                    } label: {
                        rowLabel("Version", "info.circle.fill", .gray)
                    }
                }
            }
            .motion(DesignSystem.Motion.content, value: entitlements.isPro)
            .motion(DesignSystem.Motion.content, value: entitlements.usageVersion)
            .motion(DesignSystem.Motion.content, value: aiProcessingModeRaw)
            .motion(DesignSystem.Motion.content, value: ads.isPrivacyOptionsRequired)
            .readableContentWidth()
            .navigationTitle("Settings")
            .sheet(isPresented: $showingPaywall) {
                PaywallView(source: .settings)
            }
            .onChange(of: displayModeRaw) { _, value in
                AppAnalytics.settingChanged("default_page_mode", String(value))
            }
            .onChange(of: displayDirectionRaw) { _, value in
                AppAnalytics.settingChanged("default_scroll_direction", String(value))
            }
            .onChange(of: highlightColorRaw) { _, value in
                AppAnalytics.settingChanged("highlight_color", value)
            }
            .onChange(of: aiProcessingModeRaw) { _, value in
                AppAnalytics.settingChanged("ai_processing_mode", value)
                AnalyticsUserProperties.refreshEnvironment()
            }
            .onChange(of: cloudAIConsent) { _, _ in
                AnalyticsUserProperties.refreshEnvironment()
            }
            .onChange(of: analyticsEnabled) { _, value in
                if !value { AppAnalytics.settingChanged("usage_analytics", "off") }
                AppAnalytics.isCollectionEnabled = value
                if value { AppAnalytics.settingChanged("usage_analytics", "on") }
            }
            .manageSubscriptionsSheet(isPresented: $showingManageSubscription)
            .alert(
                "Ad Privacy Choices",
                isPresented: Binding(
                    get: { privacyOptionsError != nil },
                    set: { if !$0 { privacyOptionsError = nil } }
                )
            ) {
                Button("OK") { privacyOptionsError = nil }
            } message: {
                Text(privacyOptionsError ?? "")
            }
        }
        .trackScreen(.settings)
    }
}

#Preview {
    SettingsHomeView()
}

/// Public links for the app. One place to update if the listing moves.
enum AppLinks {
    static let appStoreID = "6770882043"
    static let appStore = URL(string: "https://apps.apple.com/app/id\(appStoreID)")!
    static let writeReview = URL(string: "https://apps.apple.com/app/id\(appStoreID)?action=write-review")!
}
