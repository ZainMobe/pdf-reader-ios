import GoogleMobileAds
import UIKit

/// One preloaded interstitial for the "tool finished, tapped Done" moment.
///
/// Preloaded so it appears instantly at the break, never late after the person
/// has moved on. Ads older than `maxAge` are discarded (AdMob stops paying for
/// stale ads) and failed loads back off exponentially.
@MainActor
final class InterstitialAdController: NSObject {
    static let shared = InterstitialAdController()

    private let maxAge: TimeInterval = 55 * 60
    private let maxRetries = 6

    private var ad: InterstitialAd?
    private var loadedAt: Date?
    private var isLoading = false
    private var isShowing = false
    private var retryAttempt = 0
    private var retryTask: Task<Void, Never>?

    private var isExpired: Bool {
        guard let loadedAt else { return true }
        return Date().timeIntervalSince(loadedAt) > maxAge
    }

    func preload() {
        guard AdsManager.shared.adsActive, !isLoading, !isShowing else { return }
        if ad != nil, !isExpired { return }
        ad = nil
        isLoading = true
        let unitID = AdsConfig.unitID(.toolCompleteInterstitial)
        Task {
            do {
                let loaded = try await InterstitialAd.load(with: unitID, request: Request())
                loaded.fullScreenContentDelegate = self
                ad = loaded
                loadedAt = Date()
                retryAttempt = 0
            } catch {
                ad = nil
                AppAnalytics.log(.adLoadError, [
                    .placement: AdPlacement.toolCompleteInterstitial.rawValue,
                    .errorType: "load_\((error as NSError).code)",
                ])
                scheduleRetry()
            }
            isLoading = false
        }
    }

    private func scheduleRetry() {
        guard retryAttempt < maxRetries else { return }
        retryAttempt += 1
        // 15 s, 30 s, 1 min, 2 min, 4 min, 8 min.
        let delay = 15.0 * pow(2.0, Double(retryAttempt - 1))
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.preload()
        }
    }

    /// Records a finished tool and shows the interstitial when every rule
    /// allows it. Safe to call for Pro users, without consent, offline or with
    /// nothing loaded: it just does nothing.
    func toolCompleted() {
        AdFrequency.recordToolCompletion()
        guard AdsManager.shared.adsActive, !isShowing else { return }
        guard let ad, !isExpired else {
            preload()
            return
        }
        guard AdFrequency.canShowInterstitial() else { return }
        // An ad object can only be presented once.
        self.ad = nil
        isShowing = true
        Task {
            // Let the tool sheet finish dismissing first; presenting from a
            // view controller that is going away fails silently.
            try? await Task.sleep(for: .milliseconds(650))
            guard UIApplication.shared.applicationState == .active,
                  let root = UIApplication.topViewController() else {
                isShowing = false
                preload()
                return
            }
            ad.present(from: root)
        }
    }

    /// Drops anything loaded (consent withdrawn).
    func clear() {
        retryTask?.cancel()
        ad = nil
        retryAttempt = 0
    }
}

extension InterstitialAdController: @preconcurrency FullScreenContentDelegate {
    func adWillPresentFullScreenContent(_ ad: any FullScreenPresentingAd) {
        AdFrequency.recordFullScreenShown(interstitial: true)
        AppAnalytics.log(.adShown, [.placement: AdPlacement.toolCompleteInterstitial.rawValue])
    }

    func adDidRecordClick(_ ad: any FullScreenPresentingAd) {
        AppAnalytics.log(.adClicked, [.placement: AdPlacement.toolCompleteInterstitial.rawValue])
    }

    func adDidDismissFullScreenContent(_ ad: any FullScreenPresentingAd) {
        isShowing = false
        preload()
    }

    func ad(_ ad: any FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: any Error) {
        isShowing = false
        AppAnalytics.log(.adShowError, [
            .placement: AdPlacement.toolCompleteInterstitial.rawValue,
            .errorType: "show_\((error as NSError).code)",
        ])
        preload()
    }
}
