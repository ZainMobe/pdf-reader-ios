import SwiftUI

/// "On-device" / "Cloud" label shown at the leading edge of every AI sheet's
/// navigation bar.
///
/// A toolbar offers its leading item very little width, and the label used to
/// be squeezed into "Clo ud" or "Cl". `fixedSize` makes the bar give the chip
/// the width its text needs, on one line.
struct AIBackendChip: View {
    var body: some View {
        HStack(spacing: DesignSystem.Spacing.xs) {
            Image(systemName: "sparkles")
            Text(AIEngine.availability().backend?.displayName ?? "On-device")
                .lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }
}
