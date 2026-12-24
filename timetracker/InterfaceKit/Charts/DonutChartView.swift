import SnapKit
import UIKit

/// Shares of a whole as a ring around their total, centered in the width given.
final class DonutChartView: UIView {
    struct Slice: Equatable {
        /// Follows the slice from one configuration to the next.
        let id: String
        let title: String
        let color: UIColor
        let value: Int
        let valueText: String
    }

    private var slices: [Slice] = []
    private let rollingTotal = RollingLabel()
    private let captionLabel = UILabel()
    private lazy var marks = ChartMarks<String, ChartStrokeView>(in: self)

    init(diameter: CGFloat = 190) {
        super.init(frame: .zero)
        let totalLabel = rollingTotal.label
        totalLabel.font = Theme.font(.title3, weight: .semibold, monospacedDigits: true)
        captionLabel.font = .preferredFont(forTextStyle: .caption1)
        captionLabel.textColor = .secondaryLabel
        for label in [totalLabel, captionLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.4
            label.textAlignment = .center
        }
        let labels = UIStackView(arrangedSubviews: [rollingTotal, captionLabel])
        labels.axis = .vertical
        labels.spacing = 2
        addSubview(labels)
        snp.makeConstraints { $0.height.equalTo(diameter) }
        labels.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.lessThanOrEqualTo(diameter * 0.52)
        }
        accessibilityContainerType = .semanticGroup
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(slices: [Slice], total: String, caption: String, accessibilityTitle: String) {
        captionLabel.text = caption
        accessibilityLabel = accessibilityTitle
        guard slices != self.slices else { return }
        let isIncrease = slices.reduce(0) { $0 + $1.value } > self.slices.reduce(0) { $0 + $1.value }
        rollingTotal.label.setText(total, isIncrease: isIncrease)
        Motion.animate(self) {
            self.slices = slices
            self.setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let outer = min(bounds.width, bounds.height) / 2
        guard outer > 0 else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let thickness = outer * 0.38
        let radius = outer - thickness / 2
        let ring = UIBezierPath(
            arcCenter: center, radius: radius, startAngle: -.pi / 2, endAngle: .pi * 3 / 2, clockwise: true
        ).cgPath
        let gap = slices.count > 1 ? 3 / (2 * .pi * radius) : 0
        let total = CGFloat(max(1, slices.reduce(0) { $0 + $1.value }))
        var places: [String: (color: UIColor, extent: ClosedRange<CGFloat>)] = [:]
        var elements = [chartElement(
            label: captionLabel.text ?? "",
            value: rollingTotal.label.text ?? "",
            frame: CGRect(origin: center, size: .zero).insetBy(dx: thickness - outer, dy: thickness - outer)
        )]
        var start: CGFloat = 0
        for slice in slices {
            let share = CGFloat(slice.value) / total
            let inset = min(gap, share * 0.5) / 2
            places[slice.id] = (slice.color, start + inset ... start + share - inset)
            let angle = 2 * .pi * (start + share / 2) - .pi / 2
            let middle = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            elements.append(chartElement(
                label: slice.title,
                value: slice.valueText,
                frame: CGRect(origin: middle, size: .zero).insetBy(dx: -thickness / 2, dy: -thickness / 2)
            ))
            start += share
        }
        accessibilityElements = elements
        marks.update(slices.map(\.id)) { id, mark in
            guard let place = places[id] else { return }
            mark.frame = bounds
            mark.color = place.color
            mark.stroke(ring, width: thickness, extent: place.extent)
        } collapse: { mark in
            let middle = (mark.extent.lowerBound + mark.extent.upperBound) / 2
            mark.extent = middle ... middle
        }
    }
}
