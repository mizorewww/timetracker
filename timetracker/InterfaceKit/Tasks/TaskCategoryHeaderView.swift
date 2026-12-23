import UIKit

/// The header of a category's tasks: symbol, title, an optional chevron that
/// collapses the section and an optional menu.
final class TaskCategoryHeaderView: UIView {
    enum Style {
        case page
        /// Small text, for pickers.
        case compact
    }

    private let toggle = UIControl()
    private let chevron = DisclosureChevronView()
    private let symbolView = UIImageView()
    private let titleLabel = UILabel()
    private let forecastIcon = UIImageView(image: UIImage(systemName: "chart.line.downtrend.xyaxis"))
    private let menuButton = UIButton(configuration: .plain())
    private var onToggle: (() -> Void)?
    private var shownSectionID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        forecastIcon.preferredSymbolConfiguration = .init(textStyle: .caption1)
        forecastIcon.tintColor = .secondaryLabel
        for view in [chevron, symbolView, forecastIcon] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        let identity = UIStackView(arrangedSubviews: [chevron, symbolView, titleLabel, forecastIcon, UIView()])
        identity.spacing = 8
        identity.alignment = .center
        identity.isUserInteractionEnabled = false
        identity.pin(to: toggle)
        toggle.isAccessibilityElement = true
        toggle.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)

        menuButton.configuration?.image = UIImage(systemName: "ellipsis.circle")
        menuButton.configuration?.baseForegroundColor = .secondaryLabel
        menuButton.configuration?.contentInsets = .zero
        menuButton.showsMenuAsPrimaryAction = true
        menuButton.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            menuButton.widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),
            menuButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget),
        ])

        let row = UIStackView(arrangedSubviews: [toggle, menuButton])
        row.pin(to: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `isExpanded` is nil for a header that cannot collapse.
    static func configuration(
        for section: TaskTreeVisibleSectionModel,
        style: Style = .page,
        isExpanded: Bool? = nil,
        identifier: String? = nil,
        menu: [RowAction] = [],
        onToggle: (() -> Void)? = nil
    ) -> ViewConfiguration<TaskCategoryHeaderView> {
        ViewConfiguration(
            insets: .init(top: 4, leading: 16, bottom: 4, trailing: menu.isEmpty ? 16 : 4),
            minimumHeight: isExpanded == nil ? 0 : Theme.minimumTarget
        ) { view in
            view.configure(section, style: style, isExpanded: isExpanded, identifier: identifier, menu: menu)
            view.onToggle = onToggle
        }
    }

    private func configure(
        _ section: TaskTreeVisibleSectionModel,
        style: Style,
        isExpanded: Bool?,
        identifier: String?,
        menu: [RowAction]
    ) {
        let font = style == .page ? Theme.font(.body, weight: .semibold) : UIFont.preferredFont(forTextStyle: .caption1)
        titleLabel.font = font
        titleLabel.textColor = style == .page ? .label : .secondaryLabel
        titleLabel.text = section.title
        symbolView.preferredSymbolConfiguration = .init(font: font)
        symbolView.image = UIImage(systemName: section.iconName)
        symbolView.tintColor = UIColor(hex: section.colorHex) ?? .secondaryLabel
        forecastIcon.isHidden = section.includesInForecast

        chevron.isHidden = isExpanded == nil
        if let isExpanded {
            chevron.setExpanded(isExpanded, animated: window != nil && shownSectionID == section.id)
        }
        shownSectionID = section.id

        toggle.isUserInteractionEnabled = isExpanded != nil
        toggle.accessibilityIdentifier = identifier
        toggle.accessibilityLabel = section.title
        toggle.accessibilityValue = section.includesInForecast
            ? nil
            : AppStrings.localized("taskCategory.forecastDisabled")
        toggle.accessibilityHint = isExpanded.map { AppStrings.localized($0 ? "tasks.collapse" : "tasks.expand") }
        toggle.accessibilityTraits = isExpanded == nil ? .header : [.header, .button]

        menuButton.isHidden = menu.isEmpty
        menuButton.menu = RowAction.menu(menu)
        menuButton.accessibilityIdentifier = "tasks.category.actions.\(section.id)"
        menuButton.accessibilityLabel = "\(section.title), \(AppStrings.localized("common.more"))"
    }
}
