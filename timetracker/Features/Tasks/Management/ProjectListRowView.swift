import SnapKit
import UIKit

// MARK: - Project List Row

/// Quiet flat row content for the Projects list (Superlist / Things style):
/// icon + 1-2 line title (+ small inline repeat symbol) + minimal trailing info.
struct ProjectListRowContent: Hashable {
    enum Trailing: Hashable {
        case none
        case timer(TaskTimerActionKind)
        case running(startedAt: Date)
        case subtasks(label: String, hasRunningDescendant: Bool)
        case completedDate(String)
        case completedMark
    }

    let taskID: UUID
    /// Distinct from `taskID` on repeating tasks so crossing midnight updates
    /// the row's timer callback to the newly generated occurrence.
    let actionTaskID: UUID
    let title: String
    let visual: TaskVisualPresentation
    /// Shown only in search results so nested matches name their project.
    var parentPath: String?
    var dates: String?
    var isOverdue = false
    var isRepeating = false
    var isCompleted = false
    var trailing: Trailing = .none
    var accessibilityValue: String?
    var accessibilityHint: String?
}

final class ProjectListRowView: UIView {
    var onTimer: (() -> Void)?
    var onStartAlongside: (() -> Void)? {
        didSet { timerButton.onStartAlongside = onStartAlongside }
    }

    private let icon = IconView(.title3)
    private let titleLabel = UILabel()
    private let pathLabel = UILabel()
    private let datesLabel = UILabel()
    private let textStack = UIStackView()
    private let summaryStack = UIStackView()
    private let accessoryStack = UIStackView()
    private let runningDot = UIImageView(image: UIImage(systemName: "timer.circle.fill"))
    private let trailingTextLabel = UILabel()
    private let completedIcon = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private let elapsedLabel = ElapsedTimeLabel()
    private let timerButton = TaskTimerButton()
    private let mainStack = UIStackView()

    private var summaryFullWidth: Constraint?
    private var shown: ProjectListRowContent?
    private var isSelecting = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUpViews()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.updateForTraits()
            if let shown = view.shown {
                view.applyTitle(shown)
            }
        }
        updateForTraits()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// While rows are selected a tap anywhere selects, so the timer button is away.
    func configure(_ content: ProjectListRowContent, isSelecting: Bool) {
        guard content != shown || isSelecting != self.isSelecting else { return }
        self.isSelecting = isSelecting
        let sameTask = shown?.taskID == content.taskID
        shown = content

        let apply = { [self] in
            icon.configure(content.visual)
            icon.alpha = content.isCompleted ? 0.5 : 1

            applyTitle(content)
            pathLabel.text = content.parentPath
            pathLabel.hide(when: content.parentPath == nil)
            datesLabel.text = content.dates
            datesLabel.textColor = content.isOverdue ? .systemRed : .secondaryLabel
            datesLabel.hide(when: content.dates == nil)

            configureTrailing(content)

            summaryStack.accessibilityLabel = content.title
            summaryStack.accessibilityValueBlock = { [weak self] in
                guard let self, elapsedLabel.isHidden == false else { return content.accessibilityValue }
                return [content.accessibilityValue, elapsedLabel.text].compactMap(\.self).joined(separator: ", ")
            }
            summaryStack.accessibilityHint = content.accessibilityHint
            summaryStack.accessibilityTraits = .button
        }

        if sameTask, window != nil {
            Motion.animate(self, apply)
        } else {
            UIView.performWithoutAnimation(apply)
        }
    }

    private func setUpViews() {
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.showsExpansionTextWhenTruncated = true

        pathLabel.font = .preferredFont(forTextStyle: .caption1)
        pathLabel.textColor = .secondaryLabel
        datesLabel.font = .preferredFont(forTextStyle: .footnote)
        for label in [pathLabel, datesLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.lineBreakMode = .byTruncatingTail
        }

        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(pathLabel)
        textStack.addArrangedSubview(datesLabel)

        summaryStack.axis = .horizontal
        summaryStack.spacing = 12
        summaryStack.alignment = .center
        summaryStack.addArrangedSubview(icon)
        summaryStack.addArrangedSubview(textStack)
        summaryStack.isAccessibilityElement = true

        runningDot.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        runningDot.adjustsImageSizeForAccessibilityContentSizeCategory = true
        runningDot.tintColor = .systemGreen
        runningDot.setContentHuggingPriority(.required, for: .horizontal)
        runningDot.setContentCompressionResistancePriority(.required, for: .horizontal)

        trailingTextLabel.font = Theme.font(.subheadline, monospacedDigits: true)
        trailingTextLabel.textColor = .secondaryLabel
        trailingTextLabel.adjustsFontForContentSizeCategory = true
        trailingTextLabel.setContentHuggingPriority(.required, for: .horizontal)
        trailingTextLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        completedIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
        completedIcon.adjustsImageSizeForAccessibilityContentSizeCategory = true
        completedIcon.tintColor = .tertiaryLabel
        completedIcon.setContentHuggingPriority(.required, for: .horizontal)
        completedIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        elapsedLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        elapsedLabel.textColor = .systemGreen
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        elapsedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        timerButton.onTap = { [weak self] in self?.onTimer?() }

        accessoryStack.axis = .horizontal
        accessoryStack.spacing = 6
        accessoryStack.alignment = .center
        accessoryStack.addArrangedSubview(runningDot)
        accessoryStack.addArrangedSubview(trailingTextLabel)
        accessoryStack.addArrangedSubview(completedIcon)
        accessoryStack.addArrangedSubview(elapsedLabel)
        accessoryStack.addArrangedSubview(timerButton)
        accessoryStack.setContentHuggingPriority(.required, for: .horizontal)
        accessoryStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        mainStack.spacing = 10
        mainStack.addArrangedSubview(summaryStack)
        mainStack.addArrangedSubview(accessoryStack)
        mainStack.pin(to: self)
        // With the buttons below, nothing else gives the title its width.
        summaryStack.snp.makeConstraints { make in
            summaryFullWidth = make.width.equalTo(mainStack).constraint
        }
    }

    private func applyTitle(_ content: ProjectListRowContent) {
        let color: UIColor = content.isCompleted ? .secondaryLabel : .label
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        let attributed = NSMutableAttributedString(
            string: content.title,
            attributes: [.font: font, .foregroundColor: color]
        )
        if content.isRepeating {
            attributed.append(NSAttributedString(string: " ", attributes: [.font: font]))
            let symbolConfig = UIImage.SymbolConfiguration(
                font: .preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
            )
            if let image = UIImage(systemName: "repeat", withConfiguration: symbolConfig)?
                .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
            {
                attributed.append(NSAttributedString(attachment: NSTextAttachment(image: image)))
            }
        }
        titleLabel.attributedText = attributed
    }

    private func configureTrailing(_ content: ProjectListRowContent) {
        runningDot.hide(when: true)
        trailingTextLabel.hide(when: true)
        completedIcon.hide(when: true)
        elapsedLabel.hide(when: true)
        timerButton.hide(when: true)

        switch content.trailing {
        case .none:
            elapsedLabel.stop()
        case let .timer(kind):
            elapsedLabel.stop()
            timerButton.configure(kind: kind, taskTitle: content.title, style: .quiet)
            timerButton.hide(when: isSelecting)
        case let .running(startedAt):
            elapsedLabel.configure(startedAt: startedAt, endedAt: nil)
            elapsedLabel.hide(when: false)
            timerButton.configure(kind: .stop, taskTitle: content.title, style: .quiet)
            timerButton.hide(when: isSelecting)
        case let .subtasks(label, hasRunningDescendant):
            elapsedLabel.stop()
            runningDot.hide(when: hasRunningDescendant == false)
            trailingTextLabel.text = label
            trailingTextLabel.hide(when: false)
        case let .completedDate(text):
            elapsedLabel.stop()
            trailingTextLabel.text = text
            trailingTextLabel.hide(when: false)
        case .completedMark:
            elapsedLabel.stop()
            completedIcon.hide(when: false)
        }

        let hasVisibleAccessory = accessoryStack.arrangedSubviews.contains { $0.isHidden == false }
        accessoryStack.hide(when: hasVisibleAccessory == false)
    }

    private func updateForTraits() {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleLabel.numberOfLines = isLarge ? 0 : 2
        pathLabel.numberOfLines = isLarge ? 0 : 1
        datesLabel.numberOfLines = isLarge ? 0 : 1
        summaryFullWidth?.isActive = isLarge
        mainStack.axis = isLarge ? .vertical : .horizontal
        mainStack.alignment = isLarge ? .leading : .center
        summaryStack.alignment = isLarge ? .top : .center
    }
}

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
    private let menuButton = UIButton(configuration: .bare)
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

        let identity = UIStackView(arrangedSubviews: [iconView, titleLabel, forecastIcon, countLabel, chevron, UIView()])
        identity.spacing = 8
        identity.alignment = .center
        identity.isUserInteractionEnabled = false
        identity.pin(to: headerTapArea)
        headerTapArea.isAccessibilityElement = true
        headerTapArea.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)

        menuButton.configuration?.image = UIImage(systemName: "ellipsis")
        menuButton.configuration?.baseForegroundColor = .secondaryLabel
        menuButton.showsMenuAsPrimaryAction = true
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
        rowStack.addArrangedSubview(menuButton)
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

// MARK: - Inline "+ New Project" Row

final class InlineProjectCreateRowView: UIView, UITextFieldDelegate {
    /// Returns true if a project was created (so the field clears and stays
    /// ready for the next one); false ends editing.
    var onSubmitTitle: ((String) -> Bool)?
    /// Called when editing ends by losing focus.
    var onEndEditing: ((String) -> Void)?

    private let icon = IconView(.title3)
    private let promptLabel = UILabel()
    private let textField = UITextField()
    private let stack = UIStackView()

    private var isInlineEditing = false
    private var isEndingFromReturn = false

    override init(frame: CGRect) {
        super.init(frame: frame)

        icon.configure(symbol: "plus", tint: .secondaryLabel)

        promptLabel.text = AppStrings.localized("tasks.newProject")
        promptLabel.font = .preferredFont(forTextStyle: .body)
        promptLabel.textColor = .secondaryLabel
        promptLabel.adjustsFontForContentSizeCategory = true
        promptLabel.numberOfLines = 0

        textField.font = .preferredFont(forTextStyle: .body)
        textField.textColor = .label
        textField.placeholder = AppStrings.localized("tasks.newProject.placeholder")
        textField.adjustsFontForContentSizeCategory = true
        textField.returnKeyType = .next
        textField.clearButtonMode = .whileEditing
        textField.delegate = self
        textField.accessibilityLabel = AppStrings.localized("tasks.newProject")

        stack.axis = .horizontal
        stack.spacing = 12
        stack.alignment = .center
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(promptLabel)
        stack.addArrangedSubview(textField)
        stack.pin(to: self)

        snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(isEditing: Bool) {
        let changed = isInlineEditing != isEditing
        isInlineEditing = isEditing
        icon.configure(
            symbol: isEditing ? TaskVisualPresentation.newTaskSymbolName : "plus",
            tint: isEditing ? UIColor(resource: .accent) : .secondaryLabel
        )
        promptLabel.hide(when: isEditing)
        textField.hide(when: isEditing == false)
        isAccessibilityElement = isEditing == false
        if isEditing == false {
            accessibilityLabel = AppStrings.localized("tasks.newProject")
            accessibilityTraits = .button
            textField.text = nil
        } else if changed {
            textField.text = ""
        }
    }

    func focusField() {
        guard isInlineEditing else { return }
        textField.becomeFirstResponder()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        // Never intercept Return while an input method (e.g. Chinese Pinyin)
        // is composing candidates.
        guard textField.markedTextRange == nil else { return true }
        let raw = textField.text ?? ""
        let trimmed = UserText.singleLine(raw)
        if trimmed.isEmpty {
            isEndingFromReturn = true
            textField.resignFirstResponder()
            isEndingFromReturn = false
            _ = onSubmitTitle?("")
            return false
        }
        if onSubmitTitle?(trimmed) == true {
            textField.text = ""
            // Keep focus for continuous rapid entry.
            textField.becomeFirstResponder()
        }
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        guard isEndingFromReturn == false, isInlineEditing else { return }
        let trimmed = UserText.singleLine(textField.text ?? "")
        textField.text = nil
        onEndEditing?(trimmed)
    }
}
