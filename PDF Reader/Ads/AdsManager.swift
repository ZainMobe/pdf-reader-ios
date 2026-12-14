import AppTrackingTransparency
import GoogleMobileAds
import UserMessagingPlatform
import OSLog
import UIKit

/// Owns the ad lifecycle: consent first, then App Tracking Transparency, then
/// the SDK, then loading.
///
/// Order matters for Google and Apple policy:
/// 1. Every launch asks the User Messaging Platform (UMP) for the latest consent
///    requirements (GDPR in the EEA/UK/Switzerland, US state privacy laws).
/// 2. If a message is required it is shown, after onboarding, never on top of it.
/// 3. The ATT prompt comes after that (UMP shows it itself when an IDFA
///    explainer message is configured in AdMob; otherwise we ask here).
/// 4. Only when `canRequestAds` is true is the SDK started and an ad requested.
///
/// Pro users never see ads, the consent message or the ATT prompt. If Pro
/// lapses mid-session, ads start the next time the app becomes active.
@MainActor
@Observable
final class AdsManager {
    static let shared = AdsManager()

    private(set) var sdkReady = false
    private(set) var consentAllowsAds = false
    /// True when people must be able to reopen the consent form (Settings > Ad Privacy Choices).
    private(set) var isPrivacyOptionsRequired = false

    @ObservationIgnored private var isGatheringConsent = false
    @ObservationIgnored private var consentCheckedThisLaunch = false
    @ObservationIgnored private var sdkStartRequested = false
    private let log = Logger(subsystem: "com.wappltd.PDF-Reader", category: "Ads")

    private init() {}

    /// The one switch every placement reads. Observation re-renders banners
    /// when the entitlement, consent or SDK state changes, so a purchase
    /// removes ads from the screen immediately.
    var adsActive: Bool {
        AdsConfig.isEnabled && !EntitlementStore.shared.isPro && consentAllowsAds && sdkReady
    }

    /// Call once at launch. Consent given in an earlier session lets ads start
    /// right away, in parallel with the fresh consent check.
    func configure() {
        guard AdsConfig.isEnabled else { return }
        refreshConsentState()
        if consentAllowsAds, !EntitlementStore.shared.isPro {
            startSDK()
        }
    }

    /// Call whenever the scene becomes active. Cheap to call repeatedly: the
    /// network check runs once per launch, and again only if the form was
    /// deferred because onboarding was still showing.
    func sceneDidBecomeActive(hasSeenOnboarding: Bool) async {
        guard AdsConfig.isEnabled, !EntitlementStore.shared.isPro else { return }
        if consentAllowsAds { startSDK() }
        guard !consentCheckedThisLaunch, !isGatheringConsent else { return }
        isGatheringConsent = true
        defer { isGatheringConsent = false }

        do {
            try await requestConsentInfoUpdate()
        } catch {
            // Offline or a UMP outage: keep the consent from last session and
            // try again on the next activation.
            log.warning("Consent info update failed: \(error.localizedDescription, privacy: .public)")
            refreshConsentState()
            if consentAllowsAds { startSDK() }
            return
        }
        refreshConsentState()

        // Never cover onboarding with the consent form.
        guard hasSeenOnboarding, UIApplication.shared.applicationState == .active else { return }

        var formError: String?
        do {
            // nil: UMP presents from the top-most view controller (SwiftUI apps).
            try await ConsentForm.loadAndPresentIfRequired(from: nil)
        } catch {
            formError = (error as NSError).code.description
            log.warning("Consent form failed: \(error.localizedDescription, privacy: .public)")
        }
        consentCheckedThisLaunch = true
        refreshConsentState()
        AppAnalytics.log(.adConsent, [
            .granted: consentAllowsAds,
            .errorType: formError.map { "ump_\($0)" },
        ])

        await requestTrackingAuthorizationIfNeeded()
        if consentAllowsAds { startSDK() }
    }

    /// Settings > "Ad Privacy Choices": change or withdraw consent at any time.
    func presentPrivacyOptions() async throws {
        try await ConsentForm.presentPrivacyOptionsForm(from: nil)
        refreshConsentState()
        if consentAllowsAds {
            startSDK()
        } else {
            InterstitialAdController.shared.clear()
            RewardedAdController.shared.clear()
        }
    }

    // MARK: - Internals

    private func requestConsentInfoUpdate() async throws {
        let parameters = RequestParameters()
        #if DEBUG
        let debugSettings = DebugSettings()
        debugSettings.testDeviceIdentifiers = AdsDebug.testDeviceIdentifiers
        if AdsDebug.forceEEA { debugSettings.geography = .EEA }
        parameters.debugSettings = debugSettings
        #endif
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ConsentInformation.shared.requestConsentInfoUpdate(with: parameters) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func refreshConsentState() {
        consentAllowsAds = ConsentInformation.shared.canRequestAds
        isPrivacyOptionsRequired = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
    }

    /// Shows Apple's tracking prompt once, after the consent message, when UMP
    /// hasn't already shown it. Ads still run when the person declines; they
    /// are just not personalised with the IDFA.
    private func requestTrackingAuthorizationIfNeeded() async {
        guard ATTrackingManager.trackingAuthorizationStatus == .notDetermined else { return }
        // The prompt is silently skipped unless the app is active.
        guard UIApplication.shared.applicationState == .active else { return }
        _ = await ATTrackingManager.requestTrackingAuthorization()
    }

    private func startSDK() {
        guard !sdkStartRequested else { return }
        sdkStartRequested = true
        let configuration = MobileAds.shared.requestConfiguration
        // Productivity audience: keep creatives teen-safe.
        configuration.maxAdContentRating = .teen
        #if DEBUG
        configuration.testDeviceIdentifiers = AdsDebug.testDeviceIdentifiers
        #endif
        MobileAds.shared.start { _ in
            Task { @MainActor in
                AdsManager.shared.sdkReady = true
                InterstitialAdController.shared.preload()
            }
        }
    }

    // MARK: - Debug tools

    #if DEBUG
    /// Forget consent so the first-launch flow can be tested again.
    func resetConsentForDebug() {
        ConsentInformation.shared.reset()
        consentCheckedThisLaunch = false
        refreshConsentState()
    }

    /// Google's Ad Inspector, for checking every placement's requests.
    func presentAdInspector() {
        guard sdkReady, let root = UIApplication.topViewController() else { return }
        MobileAds.shared.presentAdInspector(from: root) { error in
            if let error { print("[Ads] Ad Inspector: \(error.localizedDescription)") }
        }
    }
    #endif
}

extension UIApplication {
    /// The view controller full-screen ads should present from: the top of the
    /// presentation stack in the foreground key window.
    static func topViewController() -> UIViewController? {
        let scene = shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
