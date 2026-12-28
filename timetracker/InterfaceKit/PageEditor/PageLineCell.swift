import SnapKit
import UIKit

/// Renders a single document line (body text, heading, regular task, or
/// elevated Next Up task) with an inline auto-growing `PageLineTextView`.
final class PageLineCell: UICollectionViewListCell {
    struct Callbacks {
        var onBeginEditing: () -> Void
        var onEndEditing: () -> Void
        var onTextChange: (String) -> Void
        var onReturn: (NSRange) -> Void
        var onPasteMultiLine: (NSRange, [String]) -> Void
        var onBackspaceAtStart: () -> Bool
        var onToggleComplete: () -> Void
        var onTapTimer: () -> Void
    }

    let textView = PageLineTextView()

    private let cardView = UIView()
    private let rootStack = UIStackView()
    private let nextUpHeaderContainer = UIView()
    private let nextUpLabel = UILabel()
    private let topRow = UIStackView()
    private let checkboxButton = PressableButton()
    private let centerContainer = UIView()
    private let centerStack = UIStackView()
    private let metadataLabel = UILabel()
    private let reasonLabel = UILabel()
    private let compactTimerControl = PageLineTimerButton()
    private let prominentTimerContainer = UIView()
    private let prominentTimerControl = PageLineTimerButton()

    private var cardTopConstraint: Constraint?
    private var cardBottomConstraint: Constraint?
    private var cardLeadingConstraint: Constraint?
    private var cardTrailingConstraint: Constraint?
    private var rootEdgesConstraint: Constraint?
    private var centerTopConstraint: Constraint?
    private var centerBottomConstraint: Constraint?

    private var shownLineID: UUID?
    private var isNextUpStyle = false
    private var callbacks: Callbacks?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        automaticallyUpdatesBackgroundConfiguration = false
        contentView.backgroundColor = .clear

        setUpViews()
        registerForTraitChanges(
            [UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]
        ) { (cell: Self, _) in
            cell.updateTraitDependentLayout()
            cell.updateCardAppearance()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setUpViews() {
        cardView.layer.cornerCurve = .continuous
        contentView.addSubview(cardView)
        cardView.snp.makeConstraints { make in
            cardTopConstraint = make.top.equalToSuperview().constraint
            cardBottomConstraint = make.bottom.equalToSuperview().priority(999).constraint
            cardLeadingConstraint = make.leading.equalToSuperview().constraint
            cardTrailingConstraint = make.trailing.equalToSuperview().constraint
        }

        // Next Up eyebrow aligned cleanly with the title column above the main row.
        nextUpLabel.font = Theme.font(.caption1, weight: .semibold)
        nextUpLabel.textColor = .tintColor
        nextUpLabel.text = AppStrings.localized("page.nextUp.badge")
        nextUpLabel.adjustsFontForContentSizeCategory = true
        nextUpLabel.numberOfLines = 1
        nextUpHeaderContainer.addSubview(nextUpLabel)
        nextUpLabel.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.leading.equalToSuperview().offset(Theme.minimumTarget)
            make.trailing.equalToSuperview()
        }

        // Checkbox button (44 x 44 minimum target)
        checkboxButton.configuration = .bare
        checkboxButton.setContentHuggingPriority(.required, for: .horizontal)
        checkboxButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        checkboxButton.snp.makeConstraints { make in
            make.size.equalTo(Theme.minimumTarget)
        }
        checkboxButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.callbacks?.onToggleComplete()
        }, for: .primaryActionTriggered)

        metadataLabel.font = .preferredFont(forTextStyle: .footnote)
        metadataLabel.textColor = .secondaryLabel
        metadataLabel.adjustsFontForContentSizeCategory = true
        metadataLabel.numberOfLines = 2

        reasonLabel.font = .preferredFont(forTextStyle: .subheadline)
        reasonLabel.textColor = .secondaryLabel
        reasonLabel.adjustsFontForContentSizeCategory = true
        reasonLabel.numberOfLines = 0

        textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.onBeginEditing = { [weak self] in self?.callbacks?.onBeginEditing() }
        textView.onEndEditing = { [weak self] in self?.callbacks?.onEndEditing() }
        textView.onTextChange = { [weak self] in self?.callbacks?.onTextChange($0) }
        textView.onReturn = { [weak self] in self?.callbacks?.onReturn($0) }
        textView.onPasteMultiLine = { [weak self] in self?.callbacks?.onPasteMultiLine($0, $1) }
        textView.onBackspaceAtStart = { [weak self] in self?.callbacks?.onBackspaceAtStart() ?? false }

        compactTimerControl.onTap = { [weak self] in self?.callbacks?.onTapTimer() }
        prominentTimerControl.onTap = { [weak self] in self?.callbacks?.onTapTimer() }

        centerStack.axis = .vertical
        centerStack.spacing = 4
        centerStack.alignment = .fill
        centerStack.addArrangedSubview(textView)
        centerStack.addArrangedSubview(metadataLabel)
        centerStack.addArrangedSubview(reasonLabel)

        // Wrap centerStack vertically centered against checkbox when single-line,
        // while guaranteeing at least 44pt tap height on every line.
        centerContainer.addSubview(centerStack)
        centerContainer.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        centerStack.snp.makeConstraints { make in
            centerTopConstraint = make.top.greaterThanOrEqualToSuperview().offset(9).constraint
            centerBottomConstraint = make.bottom.lessThanOrEqualToSuperview().inset(9).constraint
            make.centerY.equalToSuperview().priority(750)
            make.horizontalEdges.equalToSuperview()
        }

        let cardTap = UITapGestureRecognizer(target: self, action: #selector(handleCardTap(_:)))
        cardTap.cancelsTouchesInView = false
        cardView.addGestureRecognizer(cardTap)

        topRow.axis = .horizontal
        topRow.alignment = .top
        topRow.spacing = 0
        topRow.addArrangedSubview(checkboxButton)
        topRow.addArrangedSubview(centerContainer)
        topRow.addArrangedSubview(compactTimerControl)
        topRow.setCustomSpacing(8, after: centerContainer)

        prominentTimerContainer.addSubview(prominentTimerControl)
        prominentTimerControl.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.leading.equalToSuperview().offset(Theme.minimumTarget)
            make.trailing.lessThanOrEqualToSuperview()
        }

        rootStack.axis = .vertical
        rootStack.spacing = 4
        rootStack.addArrangedSubview(nextUpHeaderContainer)
        rootStack.addArrangedSubview(topRow)
        rootStack.addArrangedSubview(prominentTimerContainer)
        rootStack.setCustomSpacing(10, after: topRow)

        cardView.addSubview(rootStack)
        rootStack.snp.makeConstraints { make in
            rootEdgesConstraint = make.edges.equalToSuperview().constraint
        }
    }

    func configure(
        line: PageEditorLine,
        placeholder: String?,
        accessoryBar: UIView?,
        callbacks: Callbacks
    ) {
        let isSameLine = shownLineID == line.id
        shownLineID = line.id
        self.callbacks = callbacks
        textView.inputAccessoryView = accessoryBar
        textView.placeholderText = placeholder

        let task = line.taskInfo
        let nextUp = task?.isHighlightedNextUp == true
        isNextUpStyle = nextUp

        // Spacing and chrome by kind
        switch line.kind {
        case .heading:
            cardTopConstraint?.update(offset: 12)
            cardBottomConstraint?.update(offset: -2)
            cardLeadingConstraint?.update(offset: 16)
            cardTrailingConstraint?.update(offset: -16)
            rootEdgesConstraint?.update(inset: UIEdgeInsets.zero)
            centerTopConstraint?.update(offset: 9)
            centerBottomConstraint?.update(inset: 9)
        case .text:
            cardTopConstraint?.update(offset: 1)
            cardBottomConstraint?.update(offset: -1)
            cardLeadingConstraint?.update(offset: 16)
            cardTrailingConstraint?.update(offset: -16)
            rootEdgesConstraint?.update(inset: UIEdgeInsets.zero)
            centerTopConstraint?.update(offset: 9)
            centerBottomConstraint?.update(inset: 9)
        case .task where nextUp:
            cardTopConstraint?.update(offset: 8)
            cardBottomConstraint?.update(offset: -8)
            cardLeadingConstraint?.update(offset: 12)
            cardTrailingConstraint?.update(offset: -12)
            rootEdgesConstraint?.update(inset: UIEdgeInsets(top: 12, left: 4, bottom: 14, right: 14))
            centerTopConstraint?.update(offset: 8)
            centerBottomConstraint?.update(inset: 2)
        case .task:
            cardTopConstraint?.update(offset: 2)
            cardBottomConstraint?.update(offset: -2)
            cardLeadingConstraint?.update(offset: 6)
            cardTrailingConstraint?.update(offset: -12)
            rootEdgesConstraint?.update(inset: UIEdgeInsets.zero)
            centerTopConstraint?.update(offset: 9)
            centerBottomConstraint?.update(inset: 9)
        }
        updateCardAppearance()

        // Text styling
        let font: UIFont
        let textColor: UIColor
        let isStruckThrough: Bool
        switch line.kind {
        case .heading:
            font = Theme.font(.title2, weight: .bold)
            textColor = .label
            isStruckThrough = false
        case .text:
            font = Theme.font(.body, weight: .regular)
            textColor = .label
            isStruckThrough = false
        case .task:
            let completed = task?.isCompleted == true
            font = nextUp
                ? Theme.font(.title3, weight: .semibold)
                : Theme.font(.body, weight: .regular)
            textColor = completed ? .secondaryLabel : .label
            isStruckThrough = completed
        }

        textView.applyStyle(
            text: line.text,
            font: font,
            textColor: textColor,
            isStruckThrough: isStruckThrough,
            forceReplace: isSameLine == false
        )
        textView.accessibilityIdentifier = "page.line.text.\(line.id.uuidString)"
        textView.accessibilityLabel = accessibilityLabelForTextView(line: line)

        // Checkbox & metadata & timer
        let isTask = line.kind == .task
        checkboxButton.hide(when: isTask == false)
        nextUpHeaderContainer.hide(when: nextUp == false)

        if let task {
            configureCheckbox(task: task, lineTitle: line.text, animated: isSameLine && window != nil)

            // Secondary gray metadata & reason
            if nextUp {
                let metaText = task.metadataParts.joined(separator: " · ")
                metadataLabel.text = metaText
                metadataLabel.hide(when: metaText.isEmpty)

                let reasonText = task.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                reasonLabel.text = reasonText
                reasonLabel.hide(when: reasonText.isEmpty)
            } else {
                var allParts = task.metadataParts
                if let reason = task.reason?.trimmingCharacters(in: .whitespacesAndNewlines),
                   reason.isEmpty == false
                {
                    allParts.append(reason)
                }
                let metaText = allParts.joined(separator: " · ")
                metadataLabel.text = metaText
                metadataLabel.hide(when: metaText.isEmpty)
                reasonLabel.hide(when: true)
            }

            // Timer buttons
            let showsTimer = task.isRunning || (task.isCompleted == false && task.timerActionKind != nil)
            if nextUp {
                compactTimerControl.hide(when: true)
                compactTimerControl.stopClock()
                prominentTimerContainer.hide(when: showsTimer == false)
                if showsTimer {
                    prominentTimerControl.configure(
                        style: .prominentSolid,
                        isRunning: task.isRunning,
                        runningSince: task.runningSince,
                        actionKind: task.timerActionKind ?? .start,
                        taskTitle: line.text,
                        identifier: task.runningAccessibilityIdentifier ?? "page.line.timer.\(line.id.uuidString)"
                    )
                } else {
                    prominentTimerControl.stopClock()
                }
            } else {
                prominentTimerContainer.hide(when: true)
                prominentTimerControl.stopClock()
                compactTimerControl.hide(when: showsTimer == false)
                if showsTimer {
                    compactTimerControl.configure(
                        style: .compact,
                        isRunning: task.isRunning,
                        runningSince: task.runningSince,
                        actionKind: task.timerActionKind ?? .start,
                        taskTitle: line.text,
                        identifier: task.runningAccessibilityIdentifier ?? "page.line.timer.\(line.id.uuidString)"
                    )
                } else {
                    compactTimerControl.stopClock()
                }
            }
        } else {
            metadataLabel.hide(when: true)
            reasonLabel.hide(when: true)
            compactTimerControl.hide(when: true)
            compactTimerControl.stopClock()
            prominentTimerContainer.hide(when: true)
            prominentTimerControl.stopClock()
        }

        updateTraitDependentLayout()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        shownLineID = nil
        compactTimerControl.stopClock()
        prominentTimerControl.stopClock()
        textView.resetEcho()
    }

    @objc private func handleCardTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: cardView)
        for control in [checkboxButton, compactTimerControl, prominentTimerControl] as [UIView]
            where control.isHidden == false && control.convert(control.bounds, to: cardView).contains(point)
        {
            return
        }
        if textView.isFirstResponder == false {
            textView.becomeFirstResponder()
            textView.setCaretOffset((textView.text as NSString).length)
        }
    }

    private func configureCheckbox(task: PageEditorLine.TaskInfo, lineTitle: String, animated: Bool) {
        let isCompleted = task.isCompleted
        var config = UIButton.Configuration.bare
        let symbolName = isCompleted ? "checkmark.circle.fill" : "circle"
        let symbolStyle: UIFont.TextStyle = isNextUpStyle ? .title2 : .title3
        config.image = UIImage(
            systemName: symbolName,
            withConfiguration: UIImage.SymbolConfiguration(textStyle: symbolStyle, scale: .medium)
        )
        config.symbolContentTransition = animated ? Motion.symbolReplacement : nil
        let completedAccent = UIColor.task(hex: task.accentColorHex) ?? .tintColor
        config.baseForegroundColor = isCompleted
            ? completedAccent
            : (isNextUpStyle ? UIColor.tintColor.withAlphaComponent(0.75) : .tertiaryLabel)
        checkboxButton.configuration = config

        let stateKey = isCompleted ? "editor.checklist.state.completed" : "editor.checklist.state.incomplete"
        checkboxButton.accessibilityLabel = lineTitle.isEmpty
            ? AppStrings.localized("editor.checklist.completionControl")
            : lineTitle
        checkboxButton.accessibilityValue = AppStrings.localized(stateKey)
        checkboxButton.accessibilityHint = AppStrings.localized(
            isCompleted ? "editor.checklist.action.markIncomplete" : "editor.checklist.action.markComplete"
        )
        checkboxButton.accessibilityIdentifier = "page.line.check.\(shownLineID?.uuidString ?? "")"
    }

    private func updateCardAppearance() {
        if isNextUpStyle {
            cardView.backgroundColor = .secondarySystemBackground
            cardView.layer.cornerRadius = 14
            cardView.layer.borderWidth = 1
            cardView.layer.borderColor = UIColor.tintColor
                .resolvedColor(with: traitCollection)
                .withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.34 : 0.22)
                .cgColor
        } else {
            cardView.backgroundColor = .clear
            cardView.layer.cornerRadius = 0
            cardView.layer.borderWidth = 0
            cardView.layer.borderColor = nil
        }
    }

    private func updateTraitDependentLayout() {
        let isAccessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        metadataLabel.numberOfLines = isAccessibility ? 0 : 2
        if isNextUpStyle == false {
            if isAccessibility, compactTimerControl.isHidden == false {
                if compactTimerControl.superview !== centerStack {
                    centerStack.move(compactTimerControl)
                }
            } else if compactTimerControl.superview !== topRow {
                topRow.move(compactTimerControl)
            }
        }
    }

    private func accessibilityLabelForTextView(line: PageEditorLine) -> String {
        switch line.kind {
        case .heading: AppStrings.localized("page.toolbar.heading")
        case .text: AppStrings.localized("page.toolbar.text")
        case .task: AppStrings.localized("page.toolbar.task")
        }
    }
}

/// Compact or prominent solid timer pill built directly on `UIControl` so its
/// Auto Layout size is driven solely by its icon and live `ElapsedTimeLabel`.
final class PageLineTimerButton: UIControl {
    enum Style {
        case compact
        case prominentSolid
    }

    var onTap: (() -> Void)?

    private let stack = UIStackView()
    private let iconView = UIImageView()
    private let titleTextLabel = UILabel()
    private let elapsedLabel = ElapsedTimeLabel()
    private var leadingInset: Constraint?
    private var trailingInset: Constraint?

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted, UIAccessibility.isReduceMotionEnabled == false else { return }
            let scale: CGFloat = isHighlighted ? 0.94 : 1
            UIView.animate(
                springDuration: isHighlighted ? 0.2 : 0.4,
                bounce: isHighlighted ? 0 : 0.35,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        layer.cornerCurve = .continuous

        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleTextLabel.font = Theme.font(.subheadline, weight: .semibold)
        titleTextLabel.adjustsFontForContentSizeCategory = true
        titleTextLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleTextLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        elapsedLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        elapsedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleTextLabel)
        stack.addArrangedSubview(elapsedLabel)

        addSubview(stack)
        stack.snp.makeConstraints { make in
            make.center.equalToSuperview()
            leadingInset = make.leading.equalToSuperview().offset(14).priority(750).constraint
            trailingInset = make.trailing.equalToSuperview().inset(14).priority(750).constraint
            make.leading.greaterThanOrEqualToSuperview().offset(10)
            make.trailing.lessThanOrEqualToSuperview().inset(10)
            make.top.greaterThanOrEqualToSuperview().offset(8)
            make.bottom.lessThanOrEqualToSuperview().inset(8)
        }
        snp.makeConstraints { make in
            make.width.greaterThanOrEqualTo(Theme.minimumTarget)
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }

        addAction(UIAction { [weak self] _ in
            TaskTimerButton.playFeedback()
            self?.onTap?()
        }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    func stopClock() {
        elapsedLabel.stop()
    }

    func configure(
        style: Style,
        isRunning: Bool,
        runningSince: Date?,
        actionKind: TaskTimerActionKind,
        taskTitle: String,
        identifier: String
    ) {
        accessibilityIdentifier = identifier
        let effectiveKind: TaskTimerActionKind = isRunning ? .stop : actionKind
        accessibilityLabel = effectiveKind.accessibilityLabel(for: taskTitle)
        accessibilityHint = effectiveKind.accessibilityHint
        accessibilityTraits = isRunning ? [.button, .updatesFrequently] : .button

        if isRunning, let start = runningSince {
            elapsedLabel.configure(startedAt: start, endedAt: nil)
            elapsedLabel.hide(when: false)
            titleTextLabel.hide(when: true)
            let horizontalPadding: CGFloat = style == .prominentSolid ? 16 : 12
            leadingInset?.update(offset: horizontalPadding)
            trailingInset?.update(inset: horizontalPadding)
            iconView.image = UIImage(
                systemName: "stop.fill",
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
            )
            if style == .prominentSolid {
                backgroundColor = .systemRed
                iconView.tintColor = .white
                elapsedLabel.textColor = .white
            } else {
                backgroundColor = UIColor.systemRed.withAlphaComponent(0.14)
                iconView.tintColor = .systemRed
                elapsedLabel.textColor = .systemRed
            }
            accessibilityValueBlock = { [weak self] in
                [AppStrings.localized("status.running"), self?.elapsedLabel.text]
                    .compactMap(\.self)
                    .joined(separator: ", ")
            }
            invalidateIntrinsicContentSize()
            return
        }

        elapsedLabel.stop()
        elapsedLabel.hide(when: true)
        accessibilityValueBlock = nil
        accessibilityValue = nil
        let symbol = actionKind == .switchTimer ? "arrow.left.arrow.right" : "play.fill"
        iconView.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        )

        switch style {
        case .prominentSolid:
            leadingInset?.update(offset: 18)
            trailingInset?.update(inset: 18)
            backgroundColor = .tintColor
            iconView.tintColor = .white
            titleTextLabel.textColor = .white
            titleTextLabel.text = actionKind == .switchTimer
                ? AppStrings.localized("timer.picker.action.switch")
                : AppStrings.localized("page.action.start")
            titleTextLabel.hide(when: false)
        case .compact:
            leadingInset?.update(offset: 10)
            trailingInset?.update(inset: 10)
            backgroundColor = UIColor.tintColor.withAlphaComponent(0.12)
            iconView.tintColor = .tintColor
            titleTextLabel.hide(when: true)
        }
        invalidateIntrinsicContentSize()
    }
}

/// Generous tappable blank space below the last document line. Tapping creates
/// or focuses an empty line at the end so the user can always keep writing.
final class PageBlankTailCell: UICollectionViewCell {
    var onTap: (() -> Void)?

    private var heightConstraint: Constraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        contentView.addGestureRecognizer(tap)

        contentView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
            heightConstraint = make.height.greaterThanOrEqualTo(110).constraint
        }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = AppStrings.localized("page.blankTail.accessibilityLabel")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(minimumHeight: CGFloat, onTap: @escaping () -> Void) {
        heightConstraint?.update(offset: minimumHeight)
        self.onTap = onTap
    }

    @objc private func handleTap() {
        onTap?()
    }
}
