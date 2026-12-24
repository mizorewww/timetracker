import UIKit

/// A single line of text a chart draws itself.
struct ChartText {
    let string: NSAttributedString
    let size: CGSize

    init(_ text: String, font: UIFont, color: UIColor) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        string = NSAttributedString(
            string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]
        )
        let measured = string.size()
        size = CGSize(width: measured.width.rounded(.up), height: measured.height.rounded(.up))
    }

    /// Shortens a text wider than `rect`.
    func draw(centeredIn rect: CGRect) {
        let width = min(size.width, rect.width)
        string.draw(in: CGRect(
            x: rect.midX - width / 2, y: rect.midY - size.height / 2, width: width, height: size.height
        ))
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

/// Subviews that stand for data, one per key. Placed from `layoutSubviews`, a
/// change made through `Motion.animate` moves each mark from where it is.
final class ChartMarks<Key: Hashable, Mark: UIView> {
    private var marks: [Key: Mark] = [:]
    /// The container usually owns the marks.
    private unowned let container: UIView

    init(in container: UIView) {
        self.container = container
    }

    subscript(key: Key) -> Mark? {
        marks[key]
    }

    /// Under an animation new marks grow out of their collapsed state and those
    /// without a key shrink back into it.
    func update(_ keys: [Key], place: (Key, Mark) -> Void, collapse: @escaping (Mark) -> Void) {
        let isAnimating = UIView.inheritedAnimationDuration > 0
        var leaving = marks
        marks = [:]
        for key in keys where marks[key] == nil {
            let mark = leaving.removeValue(forKey: key) ?? UIView.withoutAnimation {
                let mark = Mark()
                container.addSubview(mark)
                place(key, mark)
                if isAnimating { collapse(mark) }
                return mark
            }
            place(key, mark)
            marks[key] = mark
        }
        for mark in leaving.values {
            guard isAnimating else {
                mark.removeFromSuperview()
                continue
            }
            Motion.animate(mark) { collapse(mark) } completion: { mark.removeFromSuperview() }
        }
    }
}

extension UIView {
    static func withoutAnimation<Result>(_ changes: () -> Result) -> Result {
        var result: Result?
        performWithoutAnimation { result = changes() }
        return result!
    }
}

/// A stroked shape whose path and extent follow view animations.
final class ChartStrokeView: UIView {
    override static var layerClass: AnyClass {
        CAShapeLayer.self
    }

    private var shape: CAShapeLayer {
        layer as! CAShapeLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        shape.fillColor = nil
        shape.lineJoin = .round
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.applyColor() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var color: UIColor? {
        didSet { applyColor() }
    }

    /// `extent` is the part of the path drawn, from 0 to 1.
    func stroke(_ path: CGPath, width: CGFloat, extent: ClosedRange<CGFloat> = 0 ... 1) {
        shape.path = path
        shape.lineWidth = width
        self.extent = extent
    }

    var extent: ClosedRange<CGFloat> = 0 ... 1 {
        didSet {
            shape.strokeStart = extent.lowerBound
            shape.strokeEnd = extent.upperBound
        }
    }

    private func applyColor() {
        shape.strokeColor = color?.resolvedColor(with: traitCollection).cgColor
    }

    /// UIKit animates only view properties; the shape's own borrow the timing
    /// it gives the background color.
    override func action(for layer: CALayer, forKey event: String) -> (any CAAction)? {
        guard ["path", "strokeStart", "strokeEnd", "strokeColor"].contains(event) else {
            return super.action(for: layer, forKey: event)
        }
        guard UIView.inheritedAnimationDuration > 0,
              let timing = super.action(for: layer, forKey: "backgroundColor") as? CABasicAnimation,
              let animation = timing.copy() as? CABasicAnimation
        else { return NSNull() }
        animation.keyPath = event
        animation.fromValue = (layer.presentation() ?? layer).value(forKey: event)
        animation.toValue = nil
        return animation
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
