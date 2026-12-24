import UIKit

/// The task color swatches plus the system color picker, shown as a popover.
final class ColorPaletteViewController: UIViewController {
    private let colorHex: String
    private let onSelect: (String) -> Void
    private let onClose: () -> Void
    private static let columns = 6

    /// `onSelect` runs for every step of a drag in the system's picker.
    init(colorHex: String, onSelect: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.colorHex = colorHex
        self.onSelect = onSelect
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "symbol.picker.color.palette"
        let hexValues = TaskColorPalette.hexValues
        let rows = stride(from: 0, to: hexValues.count, by: Self.columns).map { start in
            let row = UIStackView(arrangedSubviews: hexValues[start ..< min(start + Self.columns, hexValues.count)]
                .map(swatch))
            row.spacing = 4
            return row
        }
        let content = UIStackView(arrangedSubviews: rows + [customColorRow()])
        content.axis = .vertical
        content.spacing = 4
        content.setCustomSpacing(12, after: rows[rows.count - 1])
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: guide.topAnchor, constant: 14),
            content.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 14),
            guide.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: 14),
        ])
        let size = content.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        preferredContentSize = CGSize(width: size.width + 28, height: size.height + 28)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { onClose() }
    }

    private func swatch(_ hex: String) -> UIButton {
        let isSelected = TaskColorPalette.normalizedHex(colorHex) == hex
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.background.backgroundColor = UIColor(swatchHex: hex)
        configuration.background.strokeColor = .label.withAlphaComponent(0.15)
        configuration.background.strokeWidth = 1
        configuration.background.backgroundInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
        configuration.background.cornerRadius = 16
        configuration.cornerStyle = .fixed
        configuration.image = isSelected ? UIImage(systemName: "checkmark") : nil
        configuration.preferredSymbolConfigurationForImage = .init(pointSize: 13, weight: .bold)
        configuration.baseForegroundColor = .contrasting(withSwatchHex: hex)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.onSelect(hex)
            self?.dismiss(animated: true)
        })
        button.accessibilityLabel = TaskColorPalette.accessibilityName(for: hex)
        button.accessibilityIdentifier = "symbol.picker.color.swatch.\(hex)"
        if isSelected { button.accessibilityTraits.insert(.selected) }
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Theme.minimumTarget),
            button.heightAnchor.constraint(equalToConstant: Theme.minimumTarget),
        ])
        return button
    }

    private func customColorRow() -> UIView {
        let well = UIColorWell()
        well.supportsAlpha = false
        well.selectedColor = UIColor(swatchHex: colorHex)
        well.title = AppStrings.localized("editor.symbol.color")
        well.accessibilityLabel = well.title
        well.addAction(UIAction { [weak self, weak well] _ in
            guard let color = well?.selectedColor else { return }
            var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
            color.getRed(&red, green: &green, blue: &blue, alpha: nil)
            self?.onSelect(TaskColorPalette.hex(red: Float(red), green: Float(green), blue: Float(blue)))
        }, for: .valueChanged)
        let row = TitledControlView(control: well)
        row.titleLabel.text = well.title
        row.subtitleLabel.isHidden = true
        return row
    }
}
