import Foundation

/// Client-side pacing for full-screen ads. The AdMob frequency cap on the ad
/// unit is the backstop; this keeps the app polite even if that is
/// misconfigured:
///
/// - never on the very first tool someone completes (let the product land first),
/// - never in the first `minSessionAge` seconds after launch,
/// - at least `minInterval` between any two full-screen ads,
/// - at most `maxPerDay` interstitials per day.
enum AdFrequency {
    static let minInterval: TimeInterval = 3 * 60
    static let minSessionAge: TimeInterval = 45
    static let maxPerDay = 6

    private static let launchedAt = Date()
    private static let defaults = UserDefaults.standard
    private static let lastFullScreenKey = "ads.lastFullScreenAt"
    private static let dayKey = "ads.interstitialDay"
    private static let dayCountKey = "ads.interstitialDayCount"
    private static let completionsKey = "ads.toolCompletions"

    static func recordToolCompletion() {
        defaults.set(defaults.integer(forKey: completionsKey) + 1, forKey: completionsKey)
    }

    static func canShowInterstitial() -> Bool {
        guard defaults.integer(forKey: completionsKey) > 1 else { return false }
        guard Date().timeIntervalSince(launchedAt) >= minSessionAge else { return false }
        if let last = defaults.object(forKey: lastFullScreenKey) as? Date {
            let gap = Date().timeIntervalSince(last)
            // A negative gap means the clock moved back; don't block forever.
            if gap >= 0, gap < minInterval { return false }
        }
        return todayCount < maxPerDay
    }

    static func recordFullScreenShown(interstitial: Bool) {
        defaults.set(Date(), forKey: lastFullScreenKey)
        guard interstitial else { return }
        let count = todayCount + 1
        defaults.set(dayStamp, forKey: dayKey)
        defaults.set(count, forKey: dayCountKey)
    }

    private static var todayCount: Int {
        defaults.string(forKey: dayKey) == dayStamp ? defaults.integer(forKey: dayCountKey) : 0
    }

    private static var dayStamp: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
}

/// Daily cap on uses earned from rewarded ads, so they are a way to try Pro,
/// not a replacement for it.
enum AdRewards {
    static let maxPerDay = 3
    private static let dayKey = "ads.rewards.day"
    private static let countKey = "ads.rewards.count"

    static var canEarnMore: Bool { earnedToday < maxPerDay }

    static func recordEarned() {
        UserDefaults.standard.set(dayStamp, forKey: dayKey)
        UserDefaults.standard.set(earnedToday + 1, forKey: countKey)
    }

    private static var earnedToday: Int {
        UserDefaults.standard.string(forKey: dayKey) == dayStamp
            ? UserDefaults.standard.integer(forKey: countKey) : 0
    }

    private static var dayStamp: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
}
