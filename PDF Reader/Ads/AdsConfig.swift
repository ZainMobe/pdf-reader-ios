import Foundation
import OSLog

/// Where each ad appears. Every placement has its own AdMob ad unit so fill,
/// eCPM and revenue can be read per placement in the AdMob dashboard.
///
/// Deliberately short. AdMob policy forbids ads on screens without publisher
/// content (empty states, menus, loading or exit screens) and right next to
/// controls people tap a lot, so there is no ad in the Reader, editor, Tools
/// menu, AI tab, sheets, onboarding, Share Extension or widgets.
enum AdPlacement: String, CaseIterable {
    /// Anchored adaptive banner under the document list, only when it shows documents.
    case libraryBanner = "library_banner"
    /// Interstitial after a tool finishes and the person taps Done (a natural break).
    case toolCompleteInterstitial = "tool_complete_interstitial"
    /// Opt-in rewarded ad on the paywall that unlocks one more free use.
    case unlockRewarded = "unlock_rewarded"

    /// Info.plist key, filled from the active xcconfig.
    fileprivate var infoKey: String {
        switch self {
        case .libraryBanner: "ADMOB_BANNER_LIBRARY"
        case .toolCompleteInterstitial: "ADMOB_INTERSTITIAL_TOOL_COMPLETE"
        case .unlockRewarded: "ADMOB_REWARDED_UNLOCK"
        }
    }
}

/// AdMob IDs from Info.plist. The values come from `Config_Prod.xcconfig`
/// (Release) and `Config_Staging.xcconfig` (Debug, Google's test IDs).
enum AdsConfig {
    /// Google's public sample publisher. Its IDs only ever serve test ads.
    static let adsTurnedOn = false

    static let samplePublisher = "ca-app-pub-3940256099942544"

    static let appID: String = value(for: "GADApplicationIdentifier")

    static func unitID(_ placement: AdPlacement) -> String {
        value(for: placement.infoKey)
    }

    /// False when ads must not run in this build: an ID is missing or
    /// malformed (for example the xcconfig isn't bound to the configuration),
    /// units don't belong to the app's publisher, or a Release build still
    /// holds Google's sample IDs.
    static let isEnabled: Bool = {
        guard adsTurnedOn else { return false }
        let log = Logger(subsystem: "com.wappltd.PDF-Reader", category: "Ads")
        let units = AdPlacement.allCases.map(unitID)
        func matches(_ value: String, _ pattern: String) -> Bool {
            value.range(of: pattern, options: .regularExpression) != nil
        }
        let wellFormed = matches(appID, #"^ca-app-pub-\d{16}~\d{10}$"#)
            && units.allSatisfy { matches($0, #"^ca-app-pub-\d{16}/\d{10}$"#) }
        guard wellFormed else {
            log.error("AdMob IDs in Info.plist are missing or malformed. Ads are disabled.")
            return false
        }
        let publisher = appID.split(separator: "~").first.map(String.init) ?? ""
        guard units.allSatisfy({ $0.hasPrefix(publisher + "/") }) else {
            log.error("AdMob ad units don't belong to the app ID's publisher. Ads are disabled.")
            return false
        }
        #if !DEBUG
        if appID.hasPrefix(samplePublisher) {
            log.warning("Release build still uses Google's sample AdMob IDs. Ads are disabled.")
            return false
        }
        #endif
        return true
    }()

    private static func value(for key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

/// Debug-only switches. None of this changes a Release build.
///
/// The Simulator is a test device automatically. For a physical iPhone, run a
/// Debug build once and copy the identifiers the SDKs print to the Xcode
/// console ("To enable debug mode for this device, set: ..." from UMP and
/// "testDeviceIdentifiers = @[ ... ]" from Mobile Ads), then paste them here.
enum AdsDebug {
    static let testDeviceIdentifiers: [String] = []

    /// Pretend to be in the EEA so the GDPR message can be tested from anywhere.
    static var forceEEA: Bool {
        get { UserDefaults.standard.bool(forKey: "ads.debug.forceEEA") }
        set { UserDefaults.standard.set(newValue, forKey: "ads.debug.forceEEA") }
    }
}
