import GoogleMobileAds
import SwiftUI
import UIKit

/// Anchored adaptive banner sized to the width it's given.
///
/// Renders nothing for Pro users, before consent, when ads are disabled in
/// this build, and after a failed load (the space collapses instead of
/// leaving a gap; it retries with back-off). Collapses while the keyboard is
/// up, because a banner pressed against the keyboard invites accidental taps.
/// The height is reserved while the first ad loads so the list doesn't jump
/// under the person's finger when it arrives.
struct AdBannerSlot: View {
    let placement: AdPlacement

    @State private var width: CGFloat = 0
    @State private var failed = false
    @State private var keyboardVisible = false
    private let ads = AdsManager.shared

    var body: some View {
        if ads.adsActive {
            let adSize = largeAnchoredAdaptiveBanner(width: max(width, 320))
            let collapsed = failed || keyboardVisible
            VStack(spacing: 0) {
                if !collapsed {
                    Divider()
                }
                if width >= 320 {
                    BannerAdView(adUnitID: AdsConfig.unitID(placement), adSize: adSize, placement: placement) { loaded in
                        failed = !loaded
                    }
                    .frame(width: adSize.size.width, height: collapsed ? 0 : adSize.size.height)
                    .padding(.top, collapsed ? 0 : 4)
                    .clipped()
                    .accessibilityLabel("Advertisement")
                }
            }
            .frame(maxWidth: .infinity)
            .background(.bar)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                // Ignore sub-point jitter so the banner isn't rebuilt needlessly.
                if abs(newWidth - width) >= 1 { width = newWidth }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
        }
    }
}

/// UIKit `BannerView` wrapped for SwiftUI.
private struct BannerAdView: UIViewRepresentable {
    let adUnitID: String
    let adSize: AdSize
    let placement: AdPlacement
    let onLoadResult: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(placement: placement, onLoadResult: onLoadResult)
    }

    func makeUIView(context: Context) -> BannerView {
        let banner = BannerView(adSize: adSize)
        banner.adUnitID = adUnitID
        banner.delegate = context.coordinator
        context.coordinator.banner = banner
        context.coordinator.currentSize = adSize.size
        banner.load(Request())
        return banner
    }

    func updateUIView(_ banner: BannerView, context: Context) {
        context.coordinator.onLoadResult = onLoadResult
        // Width changed (rotation, iPad split view): request a creative that fits.
        if context.coordinator.currentSize != adSize.size {
            context.coordinator.currentSize = adSize.size
            banner.adSize = adSize
            banner.load(Request())
        }
    }

    static func dismantleUIView(_ banner: BannerView, coordinator: Coordinator) {
        coordinator.retryTask?.cancel()
        banner.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency BannerViewDelegate {
        weak var banner: BannerView?
        var currentSize: CGSize = .zero
        var onLoadResult: (Bool) -> Void
        var retryTask: Task<Void, Never>?
        private let placement: AdPlacement
        private var attempt = 0

        init(placement: AdPlacement, onLoadResult: @escaping (Bool) -> Void) {
            self.placement = placement
            self.onLoadResult = onLoadResult
        }

        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            attempt = 0
            onLoadResult(true)
        }

        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: any Error) {
            onLoadResult(false)
            AppAnalytics.log(.adLoadError, [
                .placement: placement.rawValue,
                .errorType: "load_\((error as NSError).code)",
            ])
            attempt += 1
            // 30 s, 60 s, 2 min, then every 5 min.
            let delay = min(30.0 * pow(2.0, Double(attempt - 1)), 300)
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let banner = self?.banner else { return }
                banner.load(Request())
            }
        }

        func bannerViewDidRecordClick(_ bannerView: BannerView) {
            AppAnalytics.log(.adClicked, [.placement: placement.rawValue])
        }
    }
}
