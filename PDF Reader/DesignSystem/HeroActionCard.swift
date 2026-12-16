import SwiftUI

struct HeroActionCard: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let systemImage: String
    var colors: [Color] = [.brandFill, Color(red: 0.50, green: 0.26, blue: 0.90)]

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.l) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(colors.first ?? .brand)
                .frame(width: 60, height: 60)
                .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                Text(title)
                    .font(.title3.weight(.bold))
                Text(subtitle)
                    .font(.subheadline)
                    .opacity(0.88)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
                .accessibilityHidden(true)
        }
        .padding(DesignSystem.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DesignSystem.Radius.large, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .fill(.white.opacity(0.12))
                        .frame(width: 160, height: 160)
                        .offset(x: 50, y: -70)
                }
                .clipShape(RoundedRectangle(cornerRadius: DesignSystem.Radius.large, style: .continuous))
        }
        .shadow(color: (colors.first ?? .brand).opacity(0.28), radius: 16, y: 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

#Preview {
    VStack(spacing: 16) {
        HeroActionCard(title: "Scan Document", subtitle: "Capture paper documents with OCR", systemImage: "doc.viewfinder.fill")
        HeroActionCard(title: "Ask your Library", subtitle: "Search across every PDF and get an answer with citations.", systemImage: "sparkle.magnifyingglass")
    }
    .padding()
}
