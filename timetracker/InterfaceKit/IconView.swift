import UIKit

/// A symbol in its own color. It grows with the text beside it, up to a point.
final class IconView: UIImageView {
    private let textStyle: UIFont.TextStyle
    private var symbol: String?
    /// Controls in the place of an icon stop growing there too.
    static let maximumContentSizeCategory = UIContentSizeCategory.accessibilityMedium

    init(_ textStyle: UIFont.TextStyle = .title3) {
        self.textStyle = textStyle
        super.init(frame: .zero)
        contentMode = .center
        preferredSymbolConfiguration = Self.symbolConfiguration(textStyle)
        maximumContentSizeCategory = Self.maximumContentSizeCategory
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
        let side = Self.side(textStyle, compatibleWith: traitCollection)
        let imageWidth = super.intrinsicContentSize.width
        let width = imageWidth.isFinite ? max(side, ceil(imageWidth)) : side
        return CGSize(width: width, height: side)
    }

    static func side(_ textStyle: UIFont.TextStyle = .title3, compatibleWith traits: UITraitCollection?) -> CGFloat {
        (UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traits).pointSize * 1.6).rounded(.up)
    }

    fileprivate static func symbolConfiguration(_ textStyle: UIFont.TextStyle) -> UIImage.SymbolConfiguration {
        .init(textStyle: textStyle).applying(UIImage.SymbolConfiguration(weight: .medium))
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

extension UIListContentConfiguration {
    /// Shows a symbol where rows with an `IconView` have theirs.
    mutating func showIcon(_ symbol: String?, tint: UIColor? = nil, for state: UICellConfigurationState) {
        image = symbol.flatMap { UIImage(systemName: $0) }
        imageProperties.tintColor = tint
        imageProperties.preferredSymbolConfiguration = IconView.symbolConfiguration(.title3)
        imageProperties.reservedLayoutSize.width = IconView.side(.title3, compatibleWith: state.traitCollection)
        imageToTextPadding = 12
    }
}
