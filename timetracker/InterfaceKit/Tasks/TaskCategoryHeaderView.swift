import SnapKit
import UIKit

/// The header of a category's tasks: symbol, title, an optional chevron that
/// collapses the section and an optional menu.
final class TaskCategoryHeaderView: UIView {
    private let toggle = UIControl()
    private let chevron = DisclosureChevronView()
    private let symbolView = UIImageView()
    private let titleLabel = UILabel()
    private let forecastIcon = UIImageView(image: UIImage(systemName: "chart.line.downtrend.xyaxis"))
    private let menuButton = UIButton(configuration: .bare)
    private var onToggle: (() -> Void)?
    private var shownSectionID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.adjustsFontForContentSizeCategory = true
        forecastIcon.preferredSymbolConfiguration = .init(textStyle: .caption1)
        forecastIcon.tintColor = .secondaryLabel
        for view in [chevron, symbolView, forecastIcon] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        let identity = UIStackView(arrangedSubviews: [chevron, symbolView, titleLabel, forecastIcon])
        identity.spacing = 8
        identity.alignment = .center
        identity.isUserInteractionEnabled = false
        toggle.addSubview(identity)
        identity.snp.makeConstraints { make in
            make.verticalEdges.leading.equalToSuperview()
            make.trailing.lessThanOrEqualToSuperview()
        }
        toggle.isAccessibilityElement = true
        toggle.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)

        menuButton.configuration?.image = UIImage(systemName: "ellipsis.circle")
        menuButton.configuration?.baseForegroundColor = .secondaryLabel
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

    /// `isExpanded` is nil in a list whose sections cannot collapse. A section
    /// without rows keeps the chevron's place, to line up with the others.
    static func configuration(
        for section: TaskTreeSection,
        isExpanded: Bool? = nil,
        menu: [RowAction] = [],
        onToggle: (() -> Void)? = nil
    ) -> ViewConfiguration<TaskCategoryHeaderView> {
        ViewConfiguration(
            insets: .init(top: 4, leading: 16, bottom: 4, trailing: menu.isEmpty ? 16 : 4),
            minimumHeight: isExpanded == nil ? 0 : Theme.minimumTarget
        ) { view in
            view.configure(section, isExpanded: isExpanded, menu: menu)
            view.onToggle = onToggle
        }
    }

    private func configure(
        _ section: TaskTreeSection,
        isExpanded: Bool?,
        menu: [RowAction]
    ) {
        let font = Theme.font(.body, weight: .semibold)
        titleLabel.font = font
        titleLabel.text = section.title
        symbolView.preferredSymbolConfiguration = .init(font: font)
        symbolView.image = UIImage(systemName: section.iconName)
        symbolView.tintColor = UIColor.task(hex: section.colorHex) ?? .secondaryLabel
        forecastIcon.hide(when: section.includesInForecast)

        chevron.hide(when: isExpanded == nil)
        if let isExpanded {
            chevron.setExpanded(isExpanded, animated: window != nil && shownSectionID == section.id)
        }
        shownSectionID = section.id
        let isExpanded = section.rootTaskIDs.isEmpty && section.rows.isEmpty ? nil : isExpanded
        chevron.alpha = isExpanded == nil ? 0 : 1

        toggle.isUserInteractionEnabled = isExpanded != nil
        toggle.accessibilityLabel = section.title
        toggle.accessibilityValue = section.includesInForecast
            ? nil
            : AppStrings.localized("taskCategory.forecastDisabled")
        toggle.accessibilityHint = isExpanded.map { AppStrings.localized($0 ? "tasks.collapse" : "tasks.expand") }
        toggle.accessibilityExpandedStatus = isExpanded.map { $0 ? .expanded : .collapsed } ?? .unsupported
        toggle.accessibilityTraits = isExpanded == nil ? .header : [.header, .button]

        menuButton.hide(when: menu.isEmpty)
        menuButton.menu = RowAction.menu(menu)
        menuButton.accessibilityLabel = "\(section.title), \(AppStrings.localized("common.more"))"
    }
}
