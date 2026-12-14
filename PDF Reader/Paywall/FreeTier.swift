import Foundation

/// Which family of Pro functionality a gated action belongs to. Each has
/// its own small daily allowance for free users.
enum ProFeature: String, CaseIterable {
    case aiAction
    case tool
    case editing
    case signing

    var dailyAllowance: Int {
        switch self {
        case .aiAction: 3
        case .tool: 2
        case .editing: 3
        case .signing: 1
        }
    }

    var displayName: String {
        switch self {
        case .aiAction: String(localized: "AI actions")
        case .tool: String(localized: "Pro tools")
        case .editing: String(localized: "editing actions")
        case .signing: String(localized: "signatures")
        }
    }
}

nonisolated struct FreeTierRecord: Codable, Sendable {
    var count: Int
    var windowStart: Date
    var lastSeen: Date
}

/// Metered free tier: instead of hard-locking Pro features, free users get
/// a few uses per rolling 24 hours. People who have felt the value convert at
/// a higher rate than people who only saw a lock icon. One record per feature
/// lives in the Keychain so it survives reinstalls, and a clock moved
/// backwards never starts a new window.
///
/// Turn the whole mechanism off with `isEnabled = false` to go back to
/// strict gating without touching call sites.
@MainActor
enum FreeTier {
    static let isEnabled = true

    /// Set when an action was blocked, read by the paywall to explain why.
    static var lastBlocked: ProFeature?

    private static let window: TimeInterval = 24 * 60 * 60
    private static let clockTolerance: TimeInterval = 5 * 60
    private static let legacyPrefix = "freeTier."
    private static var records: [ProFeature: FreeTierRecord] = [:]
    private static var didRemoveLegacyKeys = false

    static func remaining(_ feature: ProFeature) -> Int {
        guard isEnabled else { return 0 }
        return max(0, feature.dailyAllowance - currentRecord(feature).count)
    }

    /// Consumes one use if any remain. Returns whether the action may run.
    @discardableResult
    static func consume(_ feature: ProFeature) -> Bool {
        guard isEnabled else { return false }
        var record = currentRecord(feature)
        guard record.count < feature.dailyAllowance else { return false }
        let now = Date()
        if record.count == 0, now >= record.lastSeen.addingTimeInterval(-clockTolerance) {
            record.windowStart = now
        }
        record.count += 1
        record.lastSeen = max(record.lastSeen, now)
        records[feature] = record
        PaywallKeychain.write(record, account: account(feature))
        return true
    }

    /// Text for the paywall after a block.
    static var paywallMessage: String? {
        guard let feature = lastBlocked else { return nil }
        switch feature {
        case .aiAction: return String(localized: "You've used today's free AI actions. Pro removes the limits.")
        case .tool: return String(localized: "You've used today's free Pro tools. Pro removes the limits.")
        case .editing: return String(localized: "You've used today's free editing actions. Pro removes the limits.")
        case .signing: return String(localized: "You've used today's free signature. Pro removes the limits.")
        }
    }

    /// Label suffix for menu rows: "(2 free today)" or "(Pro)".
    static func suffix(for feature: ProFeature) -> String {
        let left = remaining(feature)
        return left > 0 ? String(localized: "(\(left) free today)") : String(localized: "(Pro)")
    }

    private static func currentRecord(_ feature: ProFeature) -> FreeTierRecord {
        removeLegacyKeysIfNeeded()
        let now = Date()
        var record = records[feature]
            ?? PaywallKeychain.read(FreeTierRecord.self, account: account(feature))
            ?? FreeTierRecord(count: 0, windowStart: now, lastSeen: now)
        let clockWentBack = now < record.lastSeen.addingTimeInterval(-clockTolerance)
        if !clockWentBack {
            if now.timeIntervalSince(record.windowStart) >= window {
                record.count = 0
                record.windowStart = now
            }
            record.lastSeen = max(record.lastSeen, now)
        }
        records[feature] = record
        return record
    }

    private static func account(_ feature: ProFeature) -> String {
        "freeTier.\(feature.rawValue)"
    }

    private static func removeLegacyKeysIfNeeded() {
        guard !didRemoveLegacyKeys else { return }
        didRemoveLegacyKeys = true
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(legacyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}
