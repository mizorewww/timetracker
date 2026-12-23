import SnapKit
import UIKit

/// Shares of a whole as one horizontal bar. Decorative: the rows or legend
/// beside it carry the values.
final class StackedBarView: UIView {
    struct Segment: Equatable {
        /// Follows the segment from one configuration to the next.
        let id: String
        let color: UIColor
        let value: Int
    }

    private var segments: [Segment] = []
    private var total = 0
    private lazy var marks = ChartMarks<String, UIView>(in: self)

    init(height: CGFloat = 16) {
        super.init(frame: .zero)
        backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.12)
        layer.cornerRadius = 3
        clipsToBounds = true
        snp.makeConstraints { $0.height.equalTo(height) }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `total` may exceed the sum of the segments.
    func configure(_ segments: [Segment], total: Int = 0) {
        guard segments != self.segments || total != self.total else { return }
        Motion.animate(self) {
            self.segments = segments
            self.total = total
            self.setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let spacing: CGFloat = 3
        let widths = StackedBarLayout.widths(
            values: segments.map(\.value), total: total, availableWidth: bounds.width, spacing: spacing
        )
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var places: [String: (color: UIColor, frame: CGRect)] = [:]
        var offset: CGFloat = 0
        for (segment, width) in zip(segments, widths) {
            places[segment.id] = (segment.color, CGRect(
                x: isRightToLeft ? bounds.width - offset - width : offset, y: 0, width: width, height: bounds.height
            ))
            offset += width + spacing
        }
        marks.update(segments.map(\.id)) { id, mark in
            guard let place = places[id] else { return }
            mark.backgroundColor = place.color
            mark.layer.cornerRadius = min(3, place.frame.width / 2)
            mark.frame = place.frame
        } collapse: { mark in
            mark.frame = CGRect(x: mark.frame.midX, y: 0, width: 0, height: mark.frame.height)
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
