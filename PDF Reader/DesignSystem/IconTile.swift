import SwiftUI

struct IconTile: View {
    let systemImage: String
    var tint: Color = .brand
    var size: CGFloat = 30

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let side = size * min(scale, 1.6)
        Image(systemName: systemImage)
            .font(.system(size: side * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .symbolRenderingMode(.hierarchical)
            .frame(width: side, height: side)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: side * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

#Preview {
    HStack {
        IconTile(systemImage: "doc.viewfinder", tint: .blue)
        IconTile(systemImage: "lock.doc", tint: .red, size: 44)
        IconTile(systemImage: "sparkles", tint: .purple, size: 56)
    }
}
