import GoogleMobileAds
import UIKit

/// Opt-in rewarded ad on the paywall: "Watch a short ad for 1 more use today".
///
/// Policy points this follows: shown only after the person taps a button that
/// says what they get; the reward is granted only from the SDK's reward
/// callback (never for a skipped or failed ad); never shown unprompted.
@MainActor
@Observable
final class RewardedAdController: NSObject {
    static let shared = RewardedAdController()

    enum Status { case idle, loading, ready, unavailable }

    private(set) var status: Status = .idle

    private let maxAge: TimeInterval = 55 * 60
    @ObservationIgnored private var ad: RewardedAd?
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var isShowing = false
    @ObservationIgnored private var earned = false
    @ObservationIgnored private var trigger: String?
    @ObservationIgnored private var completion: ((Bool) -> Void)?

    func load() {
        guard AdsManager.shared.adsActive, AdRewards.canEarnMore else {
            status = .unavailable
            return
        }
        guard status != .loading, !isShowing else { return }
        if ad != nil, let loadedAt, Date().timeIntervalSince(loadedAt) < maxAge {
            status = .ready
            return
        }
        ad = nil
        status = .loading
        let unitID = AdsConfig.unitID(.unlockRewarded)
        Task {
            do {
                let loaded = try await RewardedAd.load(with: unitID, request: Request())
                loaded.fullScreenContentDelegate = self
                ad = loaded
                loadedAt = Date()
                status = .ready
            } catch {
                ad = nil
                status = .unavailable
                AppAnalytics.log(.adLoadError, [
                    .placement: AdPlacement.unlockRewarded.rawValue,
                    .errorType: "load_\((error as NSError).code)",
                ])
            }
        }
    }

    /// Presents the ad. `completion` runs once, after the ad closes or fails
    /// to show, with whether the reward was earned.
    func show(trigger: String?, completion: @escaping (Bool) -> Void) {
        guard let ad, !isShowing, AdsManager.shared.adsActive,
              let root = UIApplication.topViewController() else {
            completion(false)
            return
        }
        self.ad = nil
        self.trigger = trigger
        self.completion = completion
        earned = false
        isShowing = true
        ad.present(from: root) { [weak self] in
            guard let self else { return }
            self.earned = true
            AdRewards.recordEarned()
            AppAnalytics.log(.adRewardEarned, [
                .placement: AdPlacement.unlockRewarded.rawValue,
                .trigger: self.trigger,
            ])
        }
    }

    func clear() {
        ad = nil
        if !isShowing { status = .idle }
    }

    private func finish() {
        guard isShowing else { return }
        isShowing = false
        status = .idle
        let completion = completion
        self.completion = nil
        completion?(earned)
    }
}

extension RewardedAdController: @preconcurrency FullScreenContentDelegate {
    func adWillPresentFullScreenContent(_ ad: any FullScreenPresentingAd) {
        AdFrequency.recordFullScreenShown(interstitial: false)
        AppAnalytics.log(.adShown, [
            .placement: AdPlacement.unlockRewarded.rawValue,
            .trigger: trigger,
        ])
    }

    func adDidRecordClick(_ ad: any FullScreenPresentingAd) {
        AppAnalytics.log(.adClicked, [.placement: AdPlacement.unlockRewarded.rawValue])
    }

    func adDidDismissFullScreenContent(_ ad: any FullScreenPresentingAd) {
        finish()
    }

    func ad(_ ad: any FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: any Error) {
        AppAnalytics.log(.adShowError, [
            .placement: AdPlacement.unlockRewarded.rawValue,
            .errorType: "show_\((error as NSError).code)",
        ])
        finish()
    }
}
