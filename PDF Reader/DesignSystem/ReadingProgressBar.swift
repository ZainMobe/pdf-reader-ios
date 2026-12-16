import SwiftUI

struct ReadingProgressBar: View {
    let progress: Double
    var height: CGFloat = 4
    var tint: Color = .brand

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(tint)
                    .frame(width: max(height, proxy.size.width * min(max(progress, 0), 1)))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Reading progress")
        .accessibilityValue(Text(min(max(progress, 0), 1), format: .percent.precision(.fractionLength(0))))
    }
}

#Preview {
    VStack(spacing: 16) {
        ReadingProgressBar(progress: 0.1)
        ReadingProgressBar(progress: 0.6)
    }
    .padding()
}
