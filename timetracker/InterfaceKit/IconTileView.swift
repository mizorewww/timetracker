import UIKit

/// The icon of a row: `.soft` draws the glyph in its color on a tint of it
/// (tasks), `.solid` a white glyph on the color (settings), `.plain` just the
/// glyph in its color (the sidebar).
final class IconTileView: UIView {
    enum Style {
        case soft
        case solid
        case plain
    }

    private let imageView = UIImageView()
    private let size: CGFloat
    private var symbol: String?

    init(size: CGFloat = 34) {
        self.size = size
        super.init(frame: .zero)
        isAccessibilityElement = false
        layer.cornerRadius = size * 0.28
        layer.cornerCurve = .continuous
        imageView.contentMode = .center
        imageView.pin(to: self)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(symbol: String, tint: UIColor, style: Style = .soft, animated: Bool = false) {
        if self.symbol != symbol, let image = UIImage(systemName: symbol) {
            if animated, UIAccessibility.isReduceMotionEnabled == false {
                imageView.setSymbolImage(image, contentTransition: .replace)
            } else {
                imageView.image = image
            }
        }
        self.symbol = symbol
        imageView.preferredSymbolConfiguration = style == .plain
            ? .init(pointSize: size * 0.62, weight: .medium)
            : .init(pointSize: size * 0.48, weight: .semibold)
        imageView.tintColor = style == .solid ? .white : tint
        backgroundColor = switch style {
        case .soft: tint.withAlphaComponent(0.16)
        case .solid: tint
        case .plain: nil
        }
    }

    func bounce() {
        guard UIAccessibility.isReduceMotionEnabled == false else { return }
        imageView.addSymbolEffect(.bounce)
    }

    func configure(_ visual: TaskVisualPresentation, style: Style = .soft) {
        configure(symbol: visual.symbolName, tint: UIColor.task(hex: visual.colorHex) ?? .systemBlue, style: style)
    }
}
