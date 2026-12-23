import SnapKit
import UIKit

/// The app's visual tokens.
enum Theme {
    static let background = UIColor.systemGroupedBackground
    static let cardBackground = UIColor.secondarySystemGroupedBackground
    static let grossTime = UIColor.systemGreen
    static let wallTime = UIColor.systemBlue
    static let focus = UIColor.systemPink

    static let cardRadius: CGFloat = 22
    static let cardPadding: CGFloat = 16
    static let sectionSpacing: CGFloat = 12
    static let minimumTarget: CGFloat = 44

    /// A text style at a given weight that still follows Dynamic Type.
    static func font(
        _ style: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        monospacedDigits: Bool = false
    ) -> UIFont {
        let size = UIFontDescriptor.preferredFontDescriptor(
            withTextStyle: style,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
        let font = monospacedDigits
            ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : UIFont.systemFont(ofSize: size, weight: weight)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: font)
    }
}

extension UIColor {
    /// A task color, adjusted for contrast against the current appearance.
    convenience init?(hex: String?) {
        guard let rgb = TaskColorPalette.sRGBComponents(for: hex) else { return nil }
        self.init { traits in
            let adapted = rgb.adapted(forDarkBackground: traits.userInterfaceStyle == .dark)
            return UIColor(red: adapted.red, green: adapted.green, blue: adapted.blue, alpha: 1)
        }
    }
}

extension UIColor {
    /// A palette color exactly as stored, for swatches.
    convenience init(swatchHex hex: String) {
        let rgb = TaskColorPalette.sRGBComponents(for: hex)
            ?? TaskColorPalette.sRGBComponents(for: ChecklistVisualSanitizer.defaultColor)!
        self.init(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }

    /// Black or white, whichever reads better on `UIColor(hex:)`.
    static func contrasting(withHex hex: String) -> UIColor {
        guard let rgb = TaskColorPalette.sRGBComponents(for: hex) else { return .white }
        return UIColor { traits in
            rgb.adapted(forDarkBackground: traits.userInterfaceStyle == .dark).prefersDarkForeground ? .black : .white
        }
    }
}

extension UIView {
    /// Adds this view to `container` and pins its edges.
    func pin(to container: UIView, insets: NSDirectionalEdgeInsets = .zero) {
        container.addSubview(self)
        snp.makeConstraints { $0.directionalEdges.equalToSuperview().inset(insets) }
    }
}
