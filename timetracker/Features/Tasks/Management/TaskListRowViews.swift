import SnapKit
import UIKit

// MARK: - Category Header Cell View

struct ProjectCategoryHeaderContent: Hashable {
    let sectionID: String
    let title: String
    let iconName: String
    let colorHex: String?
    let includesInForecast: Bool
    /// The open projects a collapsed category hides.
    let hiddenCount: Int?
    let isExpanded: Bool
    let isFirstGroup: Bool
    let hasMenu: Bool
}

final class ProjectCategoryHeaderCellView: UIView {
    private let topDivider = UIView()
    private let chevron = DisclosureChevronView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let forecastIcon = UIImageView(image: UIImage(systemName: "chart.line.downtrend.xyaxis"))
    private let countLabel = UILabel()
    private let menuButton = RowMenuButton(configuration: .bare)
    private let headerTapArea = UIControl()
    private let rowStack = UIStackView()
    private let containerStack = UIStackView()

    private var onToggle: (() -> Void)?
    private var shownSectionID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)

        topDivider.backgroundColor = .separator
        topDivider.snp.makeConstraints { make in
            make.height.equalTo(1 / max(traitCollection.displayScale, 1))
        }

        titleLabel.font = Theme.font(.subheadline, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0

        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .medium)
        iconView.adjustsImageSizeForAccessibilityContentSizeCategory = true
        forecastIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
        forecastIcon.adjustsImageSizeForAccessibilityContentSizeCategory = true
        forecastIcon.tintColor = .secondaryLabel

        countLabel.font = Theme.font(.subheadline, monospacedDigits: true)
        countLabel.textColor = .secondaryLabel
        countLabel.adjustsFontForContentSizeCategory = true

        for view in [chevron, iconView, forecastIcon, countLabel] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        let identity = UIStackView(arrangedSubviews: [iconView, titleLabel, forecastIcon, countLabel, chevron])
        identity.spacing = 8
        identity.alignment = .center
        identity.isUserInteractionEnabled = false
        identity.pin(to: headerTapArea)
        headerTapArea.isAccessibilityElement = true
        headerTapArea.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)

        menuButton.configuration?.image = UIImage(systemName: "ellipsis")
        menuButton.configuration?.baseForegroundColor = .secondaryLabel
        menuButton.setContentHuggingPriority(.required, for: .horizontal)
        menuButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        menuButton.snp.makeConstraints { make in
            make.width.greaterThanOrEqualTo(Theme.minimumTarget)
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }

        rowStack.axis = .horizontal
        rowStack.alignment = .center
        rowStack.spacing = 4
        rowStack.addArrangedSubview(headerTapArea)
        // Beside the title, as the end of the row is above the timers of the tasks below.
        rowStack.addArrangedSubview(menuButton)
        let blank = UIControl()
        blank.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)
        blank.snp.makeConstraints { $0.height.equalTo(Theme.minimumTarget).priority(.high) }
        rowStack.addArrangedSubview(blank)
        headerTapArea.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }

        containerStack.axis = .vertical
        containerStack.spacing = 10
        containerStack.addArrangedSubview(topDivider)
        containerStack.addArrangedSubview(rowStack)
        containerStack.pin(to: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        _ content: ProjectCategoryHeaderContent,
        menu: [RowAction],
        onToggle: @escaping () -> Void
    ) {
        self.onToggle = onToggle
        topDivider.hide(when: content.isFirstGroup)

        titleLabel.text = content.title
        iconView.image = UIImage(systemName: content.iconName)
        iconView.tintColor = UIColor.task(hex: content.colorHex) ?? .secondaryLabel
        forecastIcon.hide(when: content.includesInForecast)
        countLabel.text = content.hiddenCount.map { $0.formatted() }
        countLabel.hide(when: content.hiddenCount == nil)

        chevron.setExpanded(content.isExpanded, animated: window != nil && shownSectionID == content.sectionID)
        shownSectionID = content.sectionID

        headerTapArea.accessibilityLabel = content.title
        headerTapArea.accessibilityValue = ListFormatter.localizedString(byJoining: [
            countLabel.text,
            content.includesInForecast ? nil : AppStrings.localized("taskCategory.forecastDisabled"),
        ].compactMap(\.self))
        headerTapArea.accessibilityHint = AppStrings.localized(content.isExpanded ? "tasks.collapse" : "tasks.expand")
        headerTapArea.accessibilityExpandedStatus = content.isExpanded ? .expanded : .collapsed
        headerTapArea.accessibilityTraits = [.header, .button]

        menuButton.hide(when: menu.isEmpty)
        menuButton.menu = RowAction.menu(menu)
        menuButton.accessibilityLabel = "\(content.title), \(AppStrings.localized("common.more"))"
    }
}

// MARK: - Inline "+ New Task" Row

final class InlineProjectCreateRowView: UIView {
    /// Runs on Return. Returns whether the title was taken, and the next one goes into another row.
    var onReturn: ((String) -> Bool)?
    /// Runs when the caret leaves a title that Return has not taken.
    var onEndEditing: ((String) -> Void)?

    /// Receives the title after every change.
    var onType: ((String) -> Void)?

    private let icon = IconView(.title3)
    private let promptLabel = UILabel()
    private let titleView = FormTextView()
    private var isTaken = false
    private var isEditing = false

    override init(frame: CGRect) {
        super.init(frame: frame)

        promptLabel.font = .preferredFont(forTextStyle: .body)
        promptLabel.adjustsFontForContentSizeCategory = true
        promptLabel.numberOfLines = 0

        titleView.isSingleParagraph = true
        titleView.returnKeyType = .next
        titleView.accessibilityLabel = AppStrings.localized("tasks.newProject")
        titleView.onChange = { [weak self] in
            guard let self else { return }
            promptLabel.isHidden = $0.isEmpty == false
            onType?(title)
        }
        titleView.onReturn = { [weak self] in
            guard let self else { return }
            // Set first: the next row takes the caret before this one hears the answer.
            isTaken = true
            isTaken = onReturn?(title) == true
        }
        titleView.onEndEditing = { [weak self] in
            guard let self, isTaken == false else { return }
            onEndEditing?(title)
        }

        let texts = UIView()
        texts.addSubview(promptLabel)
        promptLabel.snp.makeConstraints { $0.edges.equalToSuperview() }
        titleView.pin(to: texts)

        let stack = UIStackView(arrangedSubviews: [icon, texts])
        stack.spacing = 16
        stack.alignment = .center
        stack.pin(to: self)

        snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var title: String { UserText.singleLine(titleView.text) }

    func configure(isEditing: Bool) {
        icon.configure(
            symbol: isEditing ? "circle" : "plus",
            tint: isEditing ? UIColor(resource: .accent) : .secondaryLabel
        )
        promptLabel.text = AppStrings.localized(isEditing ? "tasks.newProject.placeholder" : "tasks.newProject")
        promptLabel.textColor = isEditing ? .placeholderText : .secondaryLabel
        titleView.isHidden = isEditing == false
        isAccessibilityElement = isEditing == false
        accessibilityLabel = AppStrings.localized("tasks.newProject")
        accessibilityTraits = .button
        // The row may have held another title before.
        if titleView.isFirstResponder == false, isEditing == false || self.isEditing == false || isTaken {
            isTaken = false
            titleView.replaceText("", isStruckThrough: false)
            promptLabel.isHidden = false
        }
        self.isEditing = isEditing
    }
}
