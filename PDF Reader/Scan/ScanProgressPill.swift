import SwiftUI

struct ScanProgressPill: View {
    let title: LocalizedStringKey
    var onCancel: (() -> Void)?

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            ProgressView()
            Text(title)
                .font(.footnote)
            if let onCancel {
                Button("Cancel", role: .cancel, action: onCancel)
                    .font(.footnote.weight(.semibold))
            }
        }
        .padding(.horizontal, DesignSystem.Spacing.l)
        .padding(.vertical, DesignSystem.Spacing.m)
        .compatGlass(.capsule)
    }
}
