import SnapKit
import UIKit

/// Editable header of a project/task page:
/// - Icon and color button above the title
/// - Leading completion circle + large multi-line editable title
/// - All that follows starts below the title, so that a tap a little too high
///   lands on the title and not on the circle
/// - Attribute chips (Start, Due, Remind, Repeat, Estimate, Quantity)
/// - Start/Stop timer button + running stopwatch when trackable/running
/// - Optional full-paragraph notes field (zero height when empty and not adding)
final class ProjectHeaderView: UIView {
    struct Content {
        let taskID: UUID
        let title: String
        let parentTitle: String?
        let isCompleted: Bool
        /// Which day of a repeating task this is.
        let details: String?
        /// When the task is scheduled, and what changes each of these times.
        let plan: String?
        let planActions: [RowAction]
        let visual: TaskVisualPresentation
        let attributeValues: TaskAttributeValues
        let attributeContext: TaskAttributeContext
        let attributesWhenOpened: TaskAttributeValues
        let timerKind: TaskTimerActionKind?
        /// In place of the button.
        let timerNote: String?
        let runningSince: Date?
        let notes: String
        let showsNotes: Bool
        weak var presenter: UIViewController?
        let onToggleCompletion: () -> Void
        let onTitleChange: (String) -> Void
        let onTitleReturn: () -> Void
        let onTitleEnd: () -> Void
        let onOpenParent: () -> Void
        let onSymbolTap: () -> Void
        let onAttributesChange: (TaskAttributeValues) -> Void
        let onToggleSkip: (TaskOccurrenceSkip) -> Void
        let addActions: [RowAction]
        let onTimerTap: () -> Void
        let onNotesChange: (String) -> Void
        let onNotesEnd: () -> Void
    }

    /// Between the circle's hit area and the title.
    private static let titleSpacing: CGFloat = 4
    /// Between the title, the chips and the timer button, so that a tap a little off meets none of the others.
    private static let layerSpacing: CGFloat = 24

    private let stack = UIStackView()
    private let symbolContainer = UIView()
    private let titleContainer = UIView()
    private let completionButton = CompletionButton(alignment: .leading)
    private let titleView = PageTextView(isInteractiveWhenIdle: true)
    private let symbolButton = PressableButton(type: .system)
    private let parentButton = UIButton(configuration: .plain())
    private let detailsLabel = UILabel()
    private let planButton = UIButton(configuration: .plain())
    private let detailsStack = UIStackView()
    private let chipsView = TaskAttributeChipsView()
    private let timerContainer = UIView()
    private let timerRow = UIStackView()
    private let timerButton = TaskTimerButton()
    private let elapsedLabel = ElapsedTimeLabel()
    private let timerNoteLabel = UILabel()
    private let notesContainer = UIView()
    private let notesTitle = UILabel()
    private let notesView = PageTextView(isInteractiveWhenIdle: true)
    private let separatorContainer = UIView()
    private let separator = UIView()

    private var completionCenterY: Constraint?
    private var detailsTop: Constraint?
    private var detailsBottom: Constraint?
    private var separatorHeight: Constraint?
    private var shownTaskID: UUID?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
        registerForTraitChanges([
            UITraitPreferredContentSizeCategory.self,
            UITraitDisplayScale.self,
        ]) { (view: Self, _) in
            view.updateMetrics()
        }
        updateMetrics()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ content: Content, isSelecting: Bool) {
        // None of it can be used while rows are selected.
        completionButton.alpha = isSelecting ? 0 : 1
        for view in [symbolContainer, chipsView, timerContainer] { view.alpha = isSelecting ? 0.35 : 1 }
        let isSameTask = shownTaskID == content.taskID
        shownTaskID = content.taskID

        completionButton.configure(
            isCompleted: content.isCompleted,
            colorHex: content.visual.colorHex,
            animated: isSameTask && window != nil
        )
        completionButton.accessibilityLabel = content.title.isEmpty
            ? AppStrings.localized("editor.checklist.completionControl")
            : content.title
        completionButton.onlyAction(for: .primaryActionTriggered) { [weak self] in
            self?.endEditing(true)
            content.onToggleCompletion()
        }

        titleView.onChange = content.onTitleChange
        titleView.onReturn = { _ in content.onTitleReturn() }
        titleView.onEndEditing = content.onTitleEnd
        titleView.apply(
            text: content.title,
            font: Theme.font(.title2, weight: .bold),
            color: content.isCompleted ? .secondaryLabel : .label,
            struckThrough: content.isCompleted
        )

        styleSymbolButton(visual: content.visual)
        symbolButton.onlyAction(for: .primaryActionTriggered, content.onSymbolTap)

        parentButton.configuration?.title = content.parentTitle
        parentButton.accessibilityLabel = content.parentTitle.map { String(format: AppStrings.localized("project.header.parentFormat"), $0) }
        parentButton.isHidden = content.parentTitle == nil
        parentButton.onlyAction(for: .primaryActionTriggered, content.onOpenParent)

        chipsView.presenter = content.presenter
        chipsView.onChange = content.onAttributesChange
        chipsView.onToggleSkip = content.onToggleSkip
        chipsView.addActions = content.addActions
        chipsView.configure(
            values: content.attributeValues, context: content.attributeContext, whenOpened: content.attributesWhenOpened
        )

        if let timerKind = content.timerKind {
            timerButton.configure(kind: timerKind, taskTitle: content.title, style: .prominent)
            timerButton.onTap = content.onTimerTap
            if let startedAt = content.runningSince {
                elapsedLabel.configure(startedAt: startedAt, endedAt: nil)
                timerRow.setArranged([timerButton, elapsedLabel])
            } else {
                elapsedLabel.stop()
                timerRow.setArranged([timerButton])
            }
        } else {
            elapsedLabel.stop()
            timerButton.onTap = nil
            timerNoteLabel.text = content.timerNote
            timerRow.setArranged([timerNoteLabel])
        }

        notesView.onChange = content.onNotesChange
        notesView.onEndEditing = content.onNotesEnd
        notesView.apply(
            text: content.notes,
            font: .preferredFont(forTextStyle: .body),
            color: .label,
            struckThrough: false
        )

        detailsLabel.text = content.details
        detailsLabel.hide(when: content.details == nil)
        configurePlan(content.plan, actions: content.planActions)
        var arranged: [UIView] = [symbolContainer, titleContainer, chipsView]
        if content.timerKind != nil || content.timerNote != nil { arranged.append(timerContainer) }
        if content.showsNotes { arranged.append(notesContainer) }
        arranged.append(separatorContainer)
        stack.setArranged(arranged)
        updateMetrics()
    }

    /// What changed elsewhere since the caret came, outside a refresh of the list.
    func writePending() {
        titleView.writePending()
        notesView.writePending()
    }

    func focusNotes() {
        notesView.becomeFirstResponder()
    }

    private func setUp() {
        titleView.isSingleParagraph = true
        titleView.returnKeyType = .next
        titleView.accessibilityLabel = AppStrings.localized("editor.task.name")
        titleView.accessibilityIdentifier = "task.editor.title.field"
        titleView.placeholder = AppStrings.localized("editor.task.name")

        symbolButton.accessibilityLabel = AppStrings.localized("editor.task.symbolColor")
        symbolButton.accessibilityIdentifier = "project.header.symbol"
        symbolButton.setContentHuggingPriority(.required, for: .horizontal)
        symbolButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        symbolButton.snp.makeConstraints { make in
            make.width.greaterThanOrEqualTo(Theme.minimumTarget)
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }

        symbolContainer.addSubview(symbolButton)
        symbolContainer.addSubview(parentButton)
        parentButton.configuration?.image = UIImage(systemName: "chevron.forward")
        parentButton.configuration?.imagePlacement = .trailing
        parentButton.configuration?.imagePadding = 4
        parentButton.configuration?.preferredSymbolConfigurationForImage = .init(textStyle: .caption1, scale: .small)
        parentButton.configuration?.titleLineBreakMode = .byTruncatingTail
        parentButton.configuration?.baseForegroundColor = .secondaryLabel
        parentButton.configuration?.titleTextAttributesTransformer = .init { incoming in
            var attributes = incoming
            attributes.font = .preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        parentButton.accessibilityIdentifier = "project.header.parent"
        titleContainer.addSubview(completionButton)
        titleContainer.addSubview(titleView)

        completionButton.snp.makeConstraints { make in
            make.leading.equalTo(titleContainer.layoutMarginsGuide).offset(-CompletionButton.leadingInset)
            completionCenterY = make.centerY.equalTo(titleView.snp.top).constraint
            make.bottom.lessThanOrEqualToSuperview()
        }
        symbolButton.snp.makeConstraints { make in
            make.leading.equalTo(symbolContainer.layoutMarginsGuide)
            make.verticalEdges.equalToSuperview()
        }
        parentButton.snp.makeConstraints { make in
            make.leading.equalTo(symbolButton.snp.trailing)
            make.trailing.lessThanOrEqualTo(symbolContainer.layoutMarginsGuide)
            make.verticalEdges.equalToSuperview()
        }
        titleView.snp.makeConstraints { make in
            make.top.equalToSuperview()
            make.bottom.lessThanOrEqualToSuperview()
            make.leading.equalTo(completionButton.snp.trailing).offset(Self.titleSpacing)
            make.trailing.equalTo(titleContainer.layoutMarginsGuide)
        }

        detailsLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailsLabel.textColor = .secondaryLabel
        detailsLabel.adjustsFontForContentSizeCategory = true
        detailsLabel.numberOfLines = 0
        planButton.contentHorizontalAlignment = .leading
        planButton.contentVerticalAlignment = .top
        planButton.accessibilityIdentifier = "project.header.plan"
        planButton.snp.makeConstraints { $0.height.greaterThanOrEqualTo(Theme.minimumTarget) }
        detailsStack.axis = .vertical
        detailsStack.alignment = .leading
        for view in [detailsLabel, planButton] { detailsStack.addArrangedSubview(view) }
        titleContainer.addSubview(detailsStack)
        detailsStack.snp.makeConstraints { make in
            detailsTop = make.top.equalTo(titleView.snp.bottom).constraint
            make.horizontalEdges.equalTo(titleView)
            detailsBottom = make.bottom.equalToSuperview().constraint
        }

        elapsedLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        elapsedLabel.textColor = Theme.runningTime
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)

        timerNoteLabel.font = .preferredFont(forTextStyle: .subheadline)
        timerNoteLabel.textColor = .secondaryLabel
        timerNoteLabel.adjustsFontForContentSizeCategory = true
        timerNoteLabel.numberOfLines = 0

        timerRow.spacing = 12
        timerRow.alignment = .center
        timerContainer.addSubview(timerRow)
        timerRow.snp.makeConstraints { make in
            make.top.equalToSuperview().inset(Self.layerSpacing)
            make.bottom.equalToSuperview().inset(4)
            make.leading.equalTo(timerContainer.layoutMarginsGuide)
            make.trailing.lessThanOrEqualTo(timerContainer.layoutMarginsGuide)
        }

        notesView.placeholder = AppStrings.localized("project.notes.placeholder")
        notesView.accessibilityLabel = AppStrings.localized("editor.task.notes")
        notesView.accessibilityIdentifier = "project.header.notes.field"
        notesTitle.text = AppStrings.localized("editor.task.notes")
        notesTitle.font = Theme.font(.subheadline, weight: .semibold)
        notesTitle.textColor = .secondaryLabel
        notesTitle.adjustsFontForContentSizeCategory = true
        notesTitle.isAccessibilityElement = false
        notesContainer.addSubview(notesTitle)
        notesTitle.snp.makeConstraints { make in
            make.top.equalToSuperview().inset(20)
            make.horizontalEdges.equalTo(notesContainer.layoutMarginsGuide)
        }
        notesContainer.addSubview(notesView)
        notesView.snp.makeConstraints { make in
            make.top.equalTo(notesTitle.snp.bottom).offset(4)
            make.bottom.equalToSuperview().inset(6)
            make.horizontalEdges.equalTo(notesContainer.layoutMarginsGuide)
        }

        separator.backgroundColor = .separator
        separatorContainer.addSubview(separator)
        separator.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(8)
            make.horizontalEdges.equalTo(separatorContainer.layoutMarginsGuide)
            make.bottom.equalToSuperview()
            separatorHeight = make.height.equalTo(1 / max(traitCollection.displayScale, 1)).constraint
        }

        // Only the chips scroll through the margins of the page.
        for view in [stack, symbolContainer, titleContainer, chipsView, timerContainer, notesContainer, separatorContainer] {
            view.preservesSuperviewLayoutMargins = true
        }
        chipsView.contentInsets = .init(top: Self.layerSpacing, leading: 0, bottom: 0, trailing: 0)
        stack.axis = .vertical
        stack.spacing = 2
        stack.pin(to: self)
    }

    /// One time opens at once, of several one is chosen first.
    private func configurePlan(_ plan: String?, actions: [RowAction]) {
        planButton.hide(when: plan == nil)
        planButton.configuration?.contentInsets = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
        planButton.configuration?.title = plan
        planButton.configuration?.titleTextAttributesTransformer = .init { incoming in
            var attributes = incoming
            attributes.font = .preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        planButton.menu = actions.count > 1 ? RowAction.menu(actions) : nil
        planButton.showsMenuAsPrimaryAction = actions.count > 1
        planButton.onlyAction(for: .primaryActionTriggered) { if actions.count == 1 { actions[0].handler() } }
        // The rest of the button already keeps the chips apart from its text.
        chipsView.contentInsets.top = plan == nil ? Self.layerSpacing : 0
    }

    private func styleSymbolButton(visual: TaskVisualPresentation) {
        let color = UIColor.task(hex: visual.colorHex) ?? UIColor(resource: .accent)
        var config = UIButton.Configuration.tinted()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: visual.symbolName)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .title3, scale: .medium)
        config.baseForegroundColor = color
        config.baseBackgroundColor = .secondarySystemFill
        config.contentInsets = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
        symbolButton.configuration = config
        symbolButton.accessibilityValue = TaskColorPalette.accessibilityName(for: visual.colorHex)
    }

    private func updateMetrics() {
        let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        timerRow.axis = isAX ? .vertical : .horizontal
        timerRow.alignment = isAX ? .leading : .center

        let lineHeight = Theme.font(.title2, weight: .bold).lineHeight
        completionButton.updateTraitsIfNeeded()
        let circleHeight = completionButton.intrinsicContentSize.height
        // Part of the text view, so that a tap there edits the title.
        let verticalMargin = max(6, ceil((circleHeight - lineHeight) / 2))
        titleView.textContainerInset = .init(top: verticalMargin, left: 0, bottom: verticalMargin, right: 0)
        completionCenterY?.update(offset: verticalMargin + floor(lineHeight / 2))
        detailsTop?.update(offset: -verticalMargin)
        detailsBottom?.update(inset: verticalMargin)

        separatorHeight?.update(offset: 1 / max(traitCollection.displayScale, 1))
    }
}

/// Compact row for an expanded completed subtask under "Completed n":
/// checked circle to reopen, struck-through title, and completion timestamp caption.
final class ProjectCompletedRowView: UIView {
    struct Content: Hashable {
        let taskID: UUID
        let title: String
        let colorHex: String
        let completedText: String
    }

    var onToggle: (() -> Void)?

    private let completionButton = CompletionButton(alignment: .leading)
    private let titleLabel = UILabel()
    private let completedLabel = UILabel()
    private let textStack = UIStackView()
    private var completionCenterY: Constraint?
    private var shownID: UUID?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        completedLabel.font = .preferredFont(forTextStyle: .footnote)
        completedLabel.textColor = .secondaryLabel
        completedLabel.adjustsFontForContentSizeCategory = true

        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.isLayoutMarginsRelativeArrangement = true
        textStack.insetsLayoutMarginsFromSafeArea = false
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(completedLabel)

        completionButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.onToggle?() }

        addSubview(completionButton)
        addSubview(textStack)

        completionButton.snp.makeConstraints { make in
            make.leading.equalToSuperview()
            completionCenterY = make.centerY.equalTo(titleLabel.snp.top).constraint
            make.bottom.lessThanOrEqualToSuperview()
        }
        textStack.snp.makeConstraints { make in
            make.top.trailing.bottom.equalToSuperview()
            make.leading.equalTo(completionButton.snp.trailing).offset(4)
        }

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.updateForContentSize()
        }
        updateForContentSize()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ content: Content) {
        let isSame = shownID == content.taskID
        shownID = content.taskID

        completionButton.configure(
            isCompleted: true,
            colorHex: content.colorHex,
            animated: isSame && window != nil
        )
        completionButton.accessibilityLabel = content.title

        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        titleLabel.attributedText = .strikethrough(content.title, completed: true, font: font)
        completedLabel.text = content.completedText
        completedLabel.hide(when: content.completedText.isEmpty)
        updateForContentSize()
    }

    private func updateForContentSize() {
        let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleLabel.numberOfLines = isAX ? 0 : 2
        completedLabel.numberOfLines = isAX ? 0 : 1
        let lineH = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
        completionCenterY?.update(offset: floor(lineH / 2))
        completionButton.updateTraitsIfNeeded()
        let margin = max(4, floor((completionButton.intrinsicContentSize.height - lineH) / 2))
        textStack.directionalLayoutMargins = .init(top: margin, leading: 0, bottom: margin, trailing: 4)
    }
}
