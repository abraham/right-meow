package import SwiftUI

/// Wrapping horizontal flow layout so badges and action buttons reflow cleanly at narrow window widths.
package struct FlowLayout: Layout {
    package var horizontalSpacing: CGFloat
    package var verticalSpacing: CGFloat

    package init(horizontalSpacing: CGFloat = 8, verticalSpacing: CGFloat = 8) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    package func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let result = layoutRows(maxWidth: maxWidth, subviews: subviews)
        return result.size
    }

    package func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let result = layoutRows(maxWidth: bounds.width, subviews: subviews)
        for row in result.rows {
            var x = bounds.minX
            for item in row.items {
                let y = bounds.minY + row.y + (row.height - item.size.height) / 2
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
        }
    }

    private struct RowItem {
        let index: Int
        let size: CGSize
    }

    private struct Row {
        let y: CGFloat
        let height: CGFloat
        let width: CGFloat
        let items: [RowItem]
    }

    private struct LayoutResult {
        let rows: [Row]
        let size: CGSize
    }

    private func layoutRows(maxWidth: CGFloat, subviews: Subviews) -> LayoutResult {
        var rows: [Row] = []
        var currentItems: [RowItem] = []
        var currentWidth: CGFloat = 0
        var currentHeight: CGFloat = 0
        var currentY: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for (index, subview) in subviews.enumerated() {
            let measured = subview.sizeThatFits(.unspecified)
            let itemWidth = min(measured.width, maxWidth)
            let itemSize = CGSize(width: itemWidth, height: measured.height)

            if !currentItems.isEmpty && currentWidth + horizontalSpacing + itemWidth > maxWidth {
                rows.append(Row(y: currentY, height: currentHeight, width: currentWidth, items: currentItems))
                maxRowWidth = max(maxRowWidth, currentWidth)
                currentY += currentHeight + verticalSpacing
                currentItems = []
                currentWidth = 0
                currentHeight = 0
            }

            if !currentItems.isEmpty {
                currentWidth += horizontalSpacing
            }
            currentItems.append(RowItem(index: index, size: itemSize))
            currentWidth += itemWidth
            currentHeight = max(currentHeight, itemSize.height)
        }

        if !currentItems.isEmpty {
            rows.append(Row(y: currentY, height: currentHeight, width: currentWidth, items: currentItems))
            maxRowWidth = max(maxRowWidth, currentWidth)
            currentY += currentHeight
        }

        return LayoutResult(rows: rows, size: CGSize(width: maxRowWidth, height: currentY))
    }
}
