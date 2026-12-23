import UIKit

/// Shares of a whole as one horizontal bar. Decorative: the rows or legend
/// beside it carry the values.
final class StackedBarView: UIView {
    struct Segment: Equatable {
        let color: UIColor
        let value: Int
    }

    private var segments: [Segment] = []
    private var total = 0

    init(height: CGFloat = 16) {
        super.init(frame: .zero)
        isOpaque = false
        contentMode = .redraw
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `total` may exceed the sum of the segments.
    func configure(_ segments: [Segment], total: Int = 0) {
        self.segments = segments
        self.total = total
        setNeedsDisplay()
    }

    override func draw(_: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.fillRounded(bounds, radius: 3, color: UIColor.secondaryLabel.withAlphaComponent(0.12))
        let spacing: CGFloat = 3
        let widths = StackedBarLayout.widths(
            values: segments.map(\.value), total: total, availableWidth: bounds.width, spacing: spacing
        )
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var offset: CGFloat = 0
        for (segment, width) in zip(segments, widths) {
            context.fillRounded(CGRect(
                x: isRightToLeft ? bounds.width - offset - width : offset, y: 0,
                width: width, height: bounds.height
            ), radius: 3, color: segment.color)
            offset += width + spacing
        }
    }
}

enum StackedBarLayout {
    /// Proportional widths that fill `availableWidth`, none narrower than
    /// `minimumWidth` while there is room.
    static func widths(
        values: [Int],
        total: Int,
        availableWidth: CGFloat,
        spacing: CGFloat = 3,
        minimumWidth: CGFloat = 4
    ) -> [CGFloat] {
        let contentWidth = availableWidth - CGFloat(values.count - 1) * spacing
        guard values.isEmpty == false, contentWidth > 0 else { return [] }
        let minimum = min(minimumWidth, contentWidth / CGFloat(values.count))
        let denominator = CGFloat(max(total, values.reduce(0, +), 1))
        var widths = values.map { max(minimum, contentWidth * CGFloat($0) / denominator) }

        // Widest segments give up what the minimums added, and take what an
        // incomplete total left over.
        var excess = widths.reduce(0, +) - contentWidth
        while excess > 0.0001,
              let donor = widths.indices.max(by: { widths[$0] < widths[$1] }),
              widths[donor] > minimum
        {
            let donation = min(excess, widths[donor] - minimum)
            widths[donor] -= donation
            excess -= donation
        }
        if excess < 0, let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) {
            widths[widest] -= excess
        }
        return widths
    }
}
