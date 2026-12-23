import UIKit

/// A single line of text a chart draws itself.
struct ChartText {
    let string: NSAttributedString
    let size: CGSize

    init(_ text: String, font: UIFont, color: UIColor) {
        string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let measured = string.size()
        size = CGSize(width: measured.width.rounded(.up), height: measured.height.rounded(.up))
    }

    func draw(centeredIn rect: CGRect) {
        string.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}

extension CGContext {
    func fillRounded(_ rect: CGRect, radius: CGFloat, color: UIColor) {
        guard rect.width > 0, rect.height > 0 else { return }
        setFillColor(color.cgColor)
        addPath(UIBezierPath(roundedRect: rect, cornerRadius: min(radius, rect.width / 2, rect.height / 2)).cgPath)
        fillPath()
    }
}

extension UIView {
    /// One spoken element for a mark this view draws.
    func chartElement(label: String, value: String, frame: CGRect, identifier: String? = nil) -> UIAccessibilityElement {
        let element = UIAccessibilityElement(accessibilityContainer: self)
        element.accessibilityLabel = label
        element.accessibilityValue = value
        element.accessibilityFrameInContainerSpace = frame
        element.accessibilityIdentifier = identifier
        element.accessibilityTraits = .staticText
        return element
    }
}

/// A color key: swatch and series name.
final class ChartLegendItemView: UIStackView {
    init(color: UIColor, title: String) {
        super.init(frame: .zero)
        let swatch = UIView()
        swatch.backgroundColor = color
        swatch.layer.cornerRadius = 3
        swatch.layer.cornerCurve = .continuous
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .caption1)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        addArrangedSubview(swatch)
        addArrangedSubview(label)
        spacing = 6
        alignment = .center
        NSLayoutConstraint.activate([
            swatch.widthAnchor.constraint(equalToConstant: 12),
            swatch.heightAnchor.constraint(equalToConstant: 12),
        ])
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
