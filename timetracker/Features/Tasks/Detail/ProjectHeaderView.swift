import SnapKit
import UIKit

/// Editable header of a project/task page:
/// - Icon and color button above the title, not above the circle, which completes
///   the whole project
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
        let isCompleted: Bool
        /// Which day of a repeating task this is.
        let occurrenceText: String?
        let visual: TaskVisualPresentation
        let attributeValues: TaskAttributeValues
        let attributeContext: TaskAttributeContext
        let timerKind: TaskTimerActionKind?
        let runningSince: Date?
        let notes: String
        let showsNotes: Bool
        weak var presenter: UIViewController?
        let onToggleCompletion: () -> Void
        let onTitleBegin: () -> Void
        let onTitleChange: (String) -> Void
        let onTitleReturn: () -> Void
        let onTitleEnd: () -> Void
        let onSymbolTap: () -> Void
        let onAttributesChange: (TaskAttributeValues) -> Void
        let onToggleSkip: (TaskOccurrenceSkip) -> Void
        let addActions: [RowAction]
        let onTimerTap: () -> Void
        let onStartAlongside: () -> Void
        let onNotesBegin: () -> Void
        let onNotesChange: (String) -> Void
        let onNotesEnd: () -> Void
    }

    /// Between the circle's hit area and the title.
    private static let titleSpacing: CGFloat = 4
    /// The space that the circle and the timer button keep from the chips, and take as their own.
    private static let reach: CGFloat = 16

    private let stack = UIStackView()
    private let symbolContainer = UIView()
    private let titleContainer = UIView()
    private let completionButton = CompletionButton()
    private let titleView = PageTextView(isInteractiveWhenIdle: true)
    private let symbolButton = PressableButton(type: .system)
    private let occurrenceLabel = UILabel()
    private let chipsView = TaskAttributeChipsView()
    private let timerContainer = UIView()
    private let timerRow = UIStackView()
    private let timerButton = TaskTimerButton()
    private let elapsedLabel = ElapsedTimeLabel()
    private let notesContainer = UIView()
    private let notesView = PageTextView(isInteractiveWhenIdle: true)
    private let separatorContainer = UIView()
    private let separator = UIView()

    private var completionCenterY: Constraint?
    private var occurrenceTop: Constraint?
    private var occurrenceBottom: Constraint?
    private var symbolLeading: Constraint?
    private var timerLeading: Constraint?
    private var notesLeading: Constraint?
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

    func configure(_ content: Content) {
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

        titleView.onBeginEditing = content.onTitleBegin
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

        chipsView.presenter = content.presenter
        chipsView.onChange = content.onAttributesChange
        chipsView.onToggleSkip = content.onToggleSkip
        chipsView.addActions = content.addActions
        chipsView.configure(values: content.attributeValues, context: content.attributeContext)

        if let timerKind = content.timerKind {
            timerButton.configure(kind: timerKind, taskTitle: content.title, style: .prominent)
            timerButton.onTap = content.onTimerTap
            timerButton.onStartAlongside = content.onStartAlongside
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
            timerRow.setArranged([])
        }

        notesView.onBeginEditing = content.onNotesBegin
        notesView.onChange = content.onNotesChange
        notesView.onEndEditing = content.onNotesEnd
        notesView.apply(
            text: content.notes,
            font: .preferredFont(forTextStyle: .body),
            color: .secondaryLabel,
            struckThrough: false
        )

        occurrenceLabel.text = content.occurrenceText
        var arranged: [UIView] = [symbolContainer, titleContainer, chipsView]
        if content.timerKind != nil { arranged.append(timerContainer) }
        if content.showsNotes { arranged.append(notesContainer) }
        arranged.append(separatorContainer)
        stack.setArranged(arranged)
        updateMetrics()
    }

    /// A tap that just misses the circle or the timer button must not open the menu of a chip.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        let nearest = [completionButton, timerButton].first { button in
            guard button.window != nil else { return false }
            let place = button.convert(button.bounds, to: self)
            let isBesideTitle = button === completionButton
            return place.inset(by: .init(
                top: -Self.reach, left: -Self.reach, bottom: -Self.reach, right: isBesideTitle ? 0 : -Self.reach
            )).contains(point)
        }
        return nearest ?? hit
    }

    func focusNotes() {
        notesView.becomeFirstResponder()
    }

    func focusTitle() {
        titleView.becomeFirstResponder()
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
        titleContainer.addSubview(completionButton)
        titleContainer.addSubview(titleView)

        completionButton.snp.makeConstraints { make in
            make.leading.equalTo(titleContainer.layoutMarginsGuide)
            completionCenterY = make.centerY.equalTo(titleView.snp.top).constraint
            make.bottom.lessThanOrEqualToSuperview()
        }
        symbolButton.snp.makeConstraints { make in
            symbolLeading = make.leading.equalTo(symbolContainer.layoutMarginsGuide).constraint
            make.verticalEdges.equalToSuperview()
        }
        titleView.snp.makeConstraints { make in
            make.top.equalToSuperview()
            make.bottom.lessThanOrEqualToSuperview()
            make.leading.equalTo(completionButton.snp.trailing).offset(Self.titleSpacing)
            make.trailing.equalTo(titleContainer.layoutMarginsGuide)
        }

        occurrenceLabel.font = .preferredFont(forTextStyle: .subheadline)
        occurrenceLabel.textColor = .secondaryLabel
        occurrenceLabel.adjustsFontForContentSizeCategory = true
        occurrenceLabel.numberOfLines = 0
        titleContainer.addSubview(occurrenceLabel)
        occurrenceLabel.snp.makeConstraints { make in
            occurrenceTop = make.top.equalTo(titleView.snp.bottom).constraint
            make.horizontalEdges.equalTo(titleView)
            occurrenceBottom = make.bottom.equalToSuperview().constraint
        }

        elapsedLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        elapsedLabel.textColor = Theme.runningTime
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)

        timerRow.spacing = 12
        timerRow.alignment = .center
        timerContainer.addSubview(timerRow)
        timerRow.snp.makeConstraints { make in
            make.top.equalToSuperview().inset(Self.reach)
            make.bottom.equalToSuperview().inset(4)
            timerLeading = make.leading.equalTo(timerContainer.layoutMarginsGuide).constraint
            make.trailing.lessThanOrEqualTo(timerContainer.layoutMarginsGuide)
        }

        notesView.placeholder = AppStrings.localized("project.notes.placeholder")
        notesView.accessibilityLabel = AppStrings.localized("editor.task.notes")
        notesView.accessibilityIdentifier = "project.header.notes.field"
        notesContainer.addSubview(notesView)
        notesView.snp.makeConstraints { make in
            make.verticalEdges.equalToSuperview().inset(6)
            notesLeading = make.leading.equalTo(notesContainer.layoutMarginsGuide).constraint
            make.trailing.equalTo(notesContainer.layoutMarginsGuide)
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
        stack.axis = .vertical
        stack.spacing = 2
        stack.pin(to: self)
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
        occurrenceTop?.update(offset: -verticalMargin)
        occurrenceBottom?.update(inset: verticalMargin)

        let titleLeading = completionButton.intrinsicContentSize.width + Self.titleSpacing
        symbolLeading?.update(offset: titleLeading)
        chipsView.contentInsets = .init(top: Self.reach, leading: titleLeading, bottom: 12, trailing: 0)
        timerLeading?.update(offset: titleLeading)
        notesLeading?.update(offset: titleLeading)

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

    private let completionButton = CompletionButton()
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
