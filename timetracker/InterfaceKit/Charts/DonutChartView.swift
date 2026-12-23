import UIKit

/// Shares of a whole as a ring around their total, centered in the width given.
final class DonutChartView: UIView {
    struct Slice {
        let title: String
        let color: UIColor
        let value: Int
        let valueText: String
    }

    private var slices: [Slice] = []
    private let totalLabel = UILabel()
    private let captionLabel = UILabel()

    init(diameter: CGFloat = 190) {
        super.init(frame: .zero)
        isOpaque = false
        contentMode = .redraw
        totalLabel.font = Theme.font(.title3, weight: .semibold, monospacedDigits: true)
        captionLabel.font = .preferredFont(forTextStyle: .caption1)
        captionLabel.textColor = .secondaryLabel
        for label in [totalLabel, captionLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.4
            label.textAlignment = .center
        }
        let labels = UIStackView(arrangedSubviews: [totalLabel, captionLabel])
        labels.axis = .vertical
        labels.spacing = 2
        labels.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labels)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: diameter),
            labels.centerXAnchor.constraint(equalTo: centerXAnchor),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
            labels.widthAnchor.constraint(lessThanOrEqualToConstant: diameter * 0.52),
        ])
        accessibilityContainerType = .semanticGroup
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(slices: [Slice], total: String, caption: String, accessibilityTitle: String) {
        self.slices = slices
        totalLabel.text = total
        captionLabel.text = caption
        accessibilityLabel = accessibilityTitle
        setNeedsLayout()
        setNeedsDisplay()
    }

    private struct Arc {
        let center: CGPoint
        let radius: CGFloat
        let thickness: CGFloat
        let start: CGFloat
        let end: CGFloat
    }

    private func arcs() -> [Arc] {
        let outer = min(bounds.width, bounds.height) / 2
        let thickness = outer * 0.38
        let radius = outer - thickness / 2
        let gap = slices.count > 1 ? 3 / radius : 0
        let total = CGFloat(max(1, slices.reduce(0) { $0 + $1.value }))
        var angle = -CGFloat.pi / 2
        return slices.map { slice in
            let sweep = 2 * .pi * CGFloat(slice.value) / total
            defer { angle += sweep }
            let inset = min(gap, sweep * 0.5) / 2
            return Arc(
                center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius, thickness: thickness,
                start: angle + inset, end: angle + sweep - inset
            )
        }
    }

    override func draw(_: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        for (slice, arc) in zip(slices, arcs()) {
            context.setStrokeColor(slice.color.cgColor)
            context.setLineWidth(arc.thickness)
            context.addArc(
                center: arc.center, radius: arc.radius, startAngle: arc.start, endAngle: arc.end, clockwise: false
            )
            context.strokePath()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        accessibilityElements = zip(slices, arcs()).map { slice, arc in
            let middle = (arc.start + arc.end) / 2
            let point = CGPoint(
                x: arc.center.x + arc.radius * cos(middle),
                y: arc.center.y + arc.radius * sin(middle)
            )
            return chartElement(
                label: slice.title,
                value: slice.valueText,
                frame: CGRect(origin: point, size: .zero).insetBy(dx: -arc.thickness / 2, dy: -arc.thickness / 2)
            )
        }
    }
}
