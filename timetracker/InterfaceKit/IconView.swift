import UIKit

/// A symbol in its own color. It grows with the text beside it, up to a point.
final class IconView: UIImageView {
    private let textStyle: UIFont.TextStyle
    private var symbol: String?

    init(_ textStyle: UIFont.TextStyle = .title3) {
        self.textStyle = textStyle
        super.init(frame: .zero)
        contentMode = .center
        preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: textStyle)
            .applying(UIImage.SymbolConfiguration(weight: .medium))
        maximumContentSizeCategory = .accessibilityMedium
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            setContentHuggingPriority(.required, for: axis)
            setContentCompressionResistancePriority(.required, for: axis)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.invalidateIntrinsicContentSize()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The same for every symbol, so that the titles beside them line up.
    override var intrinsicContentSize: CGSize {
        let font = UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traitCollection)
        let side = (font.pointSize * 1.6).rounded(.up)
        return CGSize(width: side, height: side)
    }

    func configure(symbol: String, tint: UIColor, animated: Bool = false) {
        if self.symbol != symbol, let image = UIImage(systemName: symbol) {
            if animated, UIAccessibility.isReduceMotionEnabled == false {
                setSymbolImage(image, contentTransition: .replace)
            } else {
                self.image = image
            }
        }
        self.symbol = symbol
        tintColor = tint
    }

    func configure(_ visual: TaskVisualPresentation) {
        configure(symbol: visual.symbolName, tint: UIColor.task(hex: visual.colorHex) ?? .systemBlue)
    }

    func bounce() {
        guard UIAccessibility.isReduceMotionEnabled == false else { return }
        addSymbolEffect(.bounce)
    }
}
