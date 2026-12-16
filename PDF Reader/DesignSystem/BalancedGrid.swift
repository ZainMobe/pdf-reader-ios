import SwiftUI

struct BalancedGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    var spacing: CGFloat = DesignSystem.Spacing.m
    @ViewBuilder var cell: (Item, Bool) -> Cell

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var columns: Int {
        if dynamicTypeSize.isAccessibilitySize { return horizontalSizeClass == .regular ? 2 : 1 }
        return horizontalSizeClass == .regular ? 3 : 2
    }

    var body: some View {
        let columns = columns
        let lastRowStart = items.count - items.count % columns
        BalancedRowsLayout(columns: columns, spacing: spacing) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                cell(item, columns > 1 && items.count % columns == 1 && index == lastRowStart)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

private struct BalancedRowsLayout: Layout {
    let columns: Int
    let spacing: CGFloat

    private func rows(_ count: Int) -> [Range<Int>] {
        let perRow = max(columns, 1)
        return stride(from: 0, to: count, by: perRow).map { $0..<min($0 + perRow, count) }
    }

    private func itemWidth(in width: CGFloat, rowCount: Int) -> CGFloat {
        max((width - spacing * CGFloat(rowCount - 1)) / CGFloat(rowCount), 0)
    }

    private func containerWidth(_ proposal: ProposedViewSize, subviews: Subviews) -> CGFloat {
        if let width = proposal.width, width.isFinite { return width }
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let perRow = CGFloat(min(max(columns, 1), subviews.count))
        return widest * perRow + spacing * max(perRow - 1, 0)
    }

    private func rowHeights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        rows(subviews.count).map { row in
            let cellWidth = itemWidth(in: width, rowCount: row.count)
            return row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = containerWidth(proposal, subviews: subviews)
        let heights = rowHeights(width: width, subviews: subviews)
        let height = heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = bounds.width
        let heights = rowHeights(width: width, subviews: subviews)
        var y = bounds.minY
        for (row, height) in zip(rows(subviews.count), heights) {
            let cellWidth = itemWidth(in: width, rowCount: row.count)
            var x = bounds.minX
            for index in row {
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: cellWidth, height: height)
                )
                x += cellWidth + spacing
            }
            y += height + spacing
        }
    }
}
