import SnapKit
import UIKit

extension UIButton.Configuration {
    /// Text or a symbol without a background. The system cuts both to the
    /// button's rounded corners, and so the edges off the outer letters.
    static var bare: Self {
        var configuration = plain()
        configuration.contentInsets = .zero
        configuration.cornerStyle = .fixed
        configuration.background.cornerRadius = 0
        return configuration
    }
}

/// The app's visual tokens.
enum Theme {
    static let background = UIColor.systemGroupedBackground
    static let grossTime = UIColor.systemGreen
    static let wallTime = UIColor.systemBlue
    static let directTime = UIColor.systemIndigo
    static let subtaskTime = UIColor.systemTeal
    static let focus = UIColor.systemPink
    static let breakTime = UIColor.systemMint
    static let runningTime = UIColor.systemRed
    /// Orange that can be read as small text.
    static let conflict = UIColor {
        $0.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.76, green: 0.255, blue: 0.047, alpha: 1)
    }

    nonisolated static let minimumTarget: CGFloat = 44
    /// A card that starts a timer with one tap.
    nonisolated static let timerCardHeight: CGFloat = 76

    /// A text style at a given weight that still follows Dynamic Type.
    static func font(
        _ style: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        monospacedDigits: Bool = false,
        compatibleWith traits: UITraitCollection? = nil
    ) -> UIFont {
        let size = UIFontDescriptor.preferredFontDescriptor(
            withTextStyle: style,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
        let font = monospacedDigits
            ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : UIFont.systemFont(ofSize: size, weight: weight)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: font, compatibleWith: traits)
    }
}

extension UIColor {
    private static var taskColors: [String: UIColor] = [:]

    /// A task color, adjusted for contrast against the current appearance. Two
    /// adapting colors are never equal, so each is made once; else every row
    /// that shows one would count as changed.
    static func task(hex: String?) -> UIColor? {
        guard let hex, let rgb = TaskColorPalette.sRGBComponents(for: hex) else { return nil }
        if let color = taskColors[hex] { return color }
        let color = UIColor { traits in
            let adapted = rgb.adapted(forDarkBackground: traits.userInterfaceStyle == .dark)
            return UIColor(red: adapted.red, green: adapted.green, blue: adapted.blue, alpha: 1)
        }
        taskColors[hex] = color
        return color
    }

    static func taskOrBlue(hex: String?) -> UIColor { task(hex: hex) ?? .systemBlue }

    /// A palette color exactly as stored, for swatches.
    convenience init(swatchHex hex: String) {
        let rgb = TaskColorPalette.sRGBComponents(for: hex)
            ?? TaskColorPalette.sRGBComponents(for: ChecklistVisualSanitizer.defaultColor)!
        self.init(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }

    /// Text on `UIColor.task(hex:)`, which is dark enough for white on a light
    /// background and light enough for black on a dark one.
    static let onTaskColor = UIColor { $0.userInterfaceStyle == .dark ? .black : .white }

    /// Black or white, whichever reads better on `UIColor(swatchHex:)`.
    static func contrasting(withSwatchHex hex: String) -> UIColor {
        TaskColorPalette.sRGBComponents(for: hex)?.prefersDarkForeground == true ? .black : .white
    }
}

extension UIView {
    /// Adds this view to `container` and pins its edges.
    func pin(to container: UIView, insets: NSDirectionalEdgeInsets = .zero) {
        container.addSubview(self)
        snp.makeConstraints { $0.directionalEdges.equalToSuperview().inset(insets) }
    }
}

extension NSAttributedString {
    /// Attributes for text struck through when completed. Explicitly writes `0`
    /// when incomplete so reused labels and text views never carry over a strike.
    static func strikethroughAttributes(
        completed: Bool,
        font: UIFont,
        color: UIColor? = nil
    ) -> [Key: Any] {
        [
            .font: font,
            .foregroundColor: color ?? (completed ? UIColor.secondaryLabel : .label),
            .strikethroughStyle: completed ? NSUnderlineStyle.single.rawValue : 0,
        ]
    }

    static func strikethrough(
        _ text: String,
        completed: Bool,
        font: UIFont,
        color: UIColor? = nil
    ) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: strikethroughAttributes(completed: completed, font: font, color: color)
        )
    }
}
