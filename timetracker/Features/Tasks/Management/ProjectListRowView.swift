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
    private let elapsedLabel = ElapsedTimeLabel()
    private let timerButton = TaskTimerButton()
    /// A control, because the list would select the row for any other view.
    private let rowGap = UIControl()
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

    // The end of the row belongs to its timer button. A tap beside it would open the project,
    // and one between two rows might start the wrong timer, so it does nothing.

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || isBesideTimer(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        guard isBesideTimer(point), let superview else { return hit }
        let isBetweenRows = superview.bounds.insetBy(dx: 0, dy: 6).contains(convert(point, to: superview)) == false
        return isBetweenRows ? rowGap : timerButton
    }

    private func isBesideTimer(_ point: CGPoint) -> Bool {
        guard timerButton.isHidden == false, accessoryStack.isHidden == false,
              let superview, superview.bounds.contains(convert(point, to: superview))
        else { return false }
        let timer = timerButton.convert(timerButton.bounds, to: self).insetBy(dx: -16, dy: 0)
        return mainStack.axis == .vertical
            ? point.y >= timer.minY && point.x <= timer.maxX
            : point.x >= timer.minX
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
        runningDot.tintColor = .systemRed
        runningDot.setContentHuggingPriority(.required, for: .horizontal)
        runningDot.setContentCompressionResistancePriority(.required, for: .horizontal)

        trailingTextLabel.font = Theme.font(.subheadline, monospacedDigits: true)
        trailingTextLabel.textColor = .secondaryLabel
        trailingTextLabel.adjustsFontForContentSizeCategory = true
        trailingTextLabel.setContentHuggingPriority(.required, for: .horizontal)
        trailingTextLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        elapsedLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        elapsedLabel.textColor = Theme.runningTime
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        elapsedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        timerButton.onTap = { [weak self] in self?.onTimer?() }

        accessoryStack.axis = .horizontal
        accessoryStack.spacing = 6
        accessoryStack.alignment = .center
        accessoryStack.addArrangedSubview(runningDot)
        accessoryStack.addArrangedSubview(trailingTextLabel)
        accessoryStack.addArrangedSubview(elapsedLabel)
        accessoryStack.addArrangedSubview(timerButton)
        accessoryStack.setContentHuggingPriority(.required, for: .horizontal)
        accessoryStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        mainStack.spacing = 10
        mainStack.addArrangedSubview(summaryStack)
        mainStack.addArrangedSubview(accessoryStack)
        mainStack.pin(to: self)
        addSubview(rowGap)
        // With the buttons below, nothing else gives the title its width.
        summaryStack.snp.makeConstraints { make in
            summaryFullWidth = make.width.equalTo(mainStack).constraint
        }
    }

    private func applyTitle(_ content: ProjectListRowContent) {
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        let attributed = NSMutableAttributedString(attributedString: .strikethrough(
            content.title,
            completed: content.isCompleted,
            font: font
        ))
        if content.isRepeating {
            attributed.append(NSAttributedString(string: " ", attributes: [.font: font]))
            // The symbol takes its size from the font, as a letter does.
            if let image = UIImage(systemName: "repeat") {
                let symbol = NSMutableAttributedString(attachment: NSTextAttachment(image: image))
                symbol.addAttributes([
                    .font: UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection),
                    .foregroundColor: UIColor.secondaryLabel,
                ], range: NSRange(location: 0, length: symbol.length))
                attributed.append(symbol)
            }
        }
        titleLabel.attributedText = attributed
    }

    private func configureTrailing(_ content: ProjectListRowContent) {
        runningDot.hide(when: true)
        trailingTextLabel.hide(when: true)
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

final class InlineProjectCreateRowView: UIView {
    /// Runs on Return. Returns whether the title was taken, and the next one goes into another row.
    var onReturn: ((String) -> Bool)?
    /// Runs when the caret leaves a title that Return has not taken.
    var onEndEditing: ((String) -> Void)?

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
        titleView.onChange = { [weak self] in self?.promptLabel.isHidden = $0.isEmpty == false }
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
        stack.spacing = 12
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
            symbol: isEditing ? TaskVisualPresentation.newTaskSymbolName : "plus",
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
