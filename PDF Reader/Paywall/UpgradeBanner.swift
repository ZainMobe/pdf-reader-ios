import SwiftUI

/// Persistent upsell card shown to free users at the top of the Library.
/// Respects a 24-hour dismissal window stored in UserDefaults so users
/// who tap "Not now" aren't nagged on every visit.
struct UpgradeBanner: View {
    let onTap: () -> Void

    @AppStorage("paywall.bannerDismissedAt") private var dismissedAt: Double = 0
    @State private var refreshTick = UUID()

    var shouldShow: Bool {
        let elapsed = Date.now.timeIntervalSince1970 - dismissedAt
        return elapsed > 86_400 // 24 hours
    }

    var body: some View {
        if shouldShow {
            Button {
                Haptics.impact(.light)
                AppAnalytics.log(.upgradeBannerTapped)
                onTap()
            } label: {
                HStack(spacing: DesignSystem.Spacing.m) {
                    IconTile(systemImage: "crown.fill", tint: .orange, size: 40)
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                        Text("Unlock PDF Editor Pro")
                            .font(.subheadline.weight(.semibold))
                        Text("AI · Edit · Sign · Free trial")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: DesignSystem.Spacing.s)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(DesignSystem.Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.brand.opacity(0.25), lineWidth: 1)
                )
            }
            .buttonStyle(.pressable)
            .contextMenu {
                Button {
                    Haptics.selection()
                    withMotion(DesignSystem.Motion.layout) {
                        dismissedAt = Date.now.timeIntervalSince1970
                        refreshTick = UUID()
                    }
                    AppAnalytics.log(.upgradeBannerDismissed)
                } label: {
                    Label("Not now", systemImage: "clock")
                }
            }
            .transition(DesignSystem.Motion.dropTransition)
        }
    }
}
