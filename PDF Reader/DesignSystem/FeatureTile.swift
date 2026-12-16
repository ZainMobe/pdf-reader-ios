import SwiftUI

struct FeatureTile: View {
    enum Badge: Equatable {
        case pro
        case locked
    }

    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let systemImage: String
    var tint: Color = .brand
    var badge: Badge? = nil
    var isWide: Bool = false

    var body: some View {
        Group {
            if isWide {
                HStack(spacing: DesignSystem.Spacing.m) {
                    IconTile(systemImage: systemImage, tint: tint, size: 40)
                    labels
                    Spacer(minLength: 0)
                    badgeView
                }
            } else {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
                    HStack(alignment: .top) {
                        IconTile(systemImage: systemImage, tint: tint, size: 40)
                        Spacer(minLength: 0)
                        badgeView
                    }
                    labels
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .motion(DesignSystem.Motion.bouncy, value: badge)
        .accessibilityElement(children: .combine)
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(isWide ? 2 : 3)
                .multilineTextAlignment(.leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var badgeView: some View {
        switch badge {
        case .pro:
            Text("PRO")
                .font(.caption2.weight(.heavy))
                .tracking(0.5)
                .foregroundStyle(.tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.brand.opacity(0.14), in: Capsule())
                .transition(DesignSystem.Motion.transition(.scale(scale: 0.6).combined(with: .opacity)))
                .accessibilityLabel("Pro feature")
        case .locked:
            Image(systemName: "lock.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(.quaternary, in: Circle())
                .transition(DesignSystem.Motion.transition(.scale(scale: 0.6).combined(with: .opacity)))
                .accessibilityLabel("Locked, Pro feature")
        case nil:
            EmptyView()
        }
    }
}

#Preview {
    VStack {
        HStack {
            FeatureTile(title: "Merge PDFs", subtitle: "Combine multiple PDFs into one", systemImage: "doc.on.doc", tint: .orange, badge: .pro)
            FeatureTile(title: "Split PDF", subtitle: "Break a PDF into two documents", systemImage: "rectangle.split.2x1", tint: .teal, badge: .locked)
        }
        .fixedSize(horizontal: false, vertical: true)
        FeatureTile(title: "Compress PDF", subtitle: "Reduce file size for sharing", systemImage: "arrow.down.right.and.arrow.up.left", tint: .green, isWide: true)
    }
    .padding()
    .background(Color(uiColor: .systemGroupedBackground))
}
