import SnapKit
import UIKit

/// Editable header of a project/task page:
/// - Leading completion circle + large multi-line editable title + trailing icon/color button
/// - Attribute chips (Start, Due, Remind, Repeat, Estimate, Quantity)
/// - Start/Stop timer button + running stopwatch when trackable/running
/// - Optional full-paragraph notes field (zero height when empty and not adding)
final class ProjectHeaderView: UIView {
    struct Content {
        let taskID: UUID
        let title: String
        let isCompleted: Bool
        let visual: TaskVisualPresentation
        let attributeValues: TaskAttributeValues
        let attributeContext: TaskAttributeContext
        let timerKind: TaskTimerActionKind?
        let runningSince: Date?
        let notes: String
        let showsNotes: Bool
        weak var presenter: UIViewController?
        weak var undoManager: UndoManager?
        let onToggleCompletion: () -> Void
        let onTitleBegin: () -> Void
        let onTitleChange: (String) -> Void
        let onTitleReturn: () -> Void
        let onTitleEnd: () -> Void
        let onSymbolTap: () -> Void
        let onAttributesChange: (TaskAttributeValues) -> Void
        let onSkipLatestOccurrence: (UUID) -> Void
        let onTimerTap: () -> Void
        let onStartAlongside: () -> Void
        let onNotesBegin: () -> Void
        let onNotesChange: (String) -> Void
        let onNotesEnd: () -> Void
    }

    private let stack = UIStackView()
    private let titleContainer = UIView()
    private let completionButton = CompletionButton()
    private let titleView = ProjectHeaderTextView()
    private let symbolButton = PressableButton(type: .system)
    private let chipsView = TaskAttributeChipsView()
    private let timerContainer = UIView()
    private let timerRow = UIStackView()
    private let timerButton = TaskTimerButton()
    private let elapsedLabel = ElapsedTimeLabel()
    private let notesContainer = UIView()
    private let notesView = ProjectHeaderTextView()
    private let separatorContainer = UIView()
    private let separator = UIView()

    private var completionCenterY: Constraint?
    private var titleTopMargin: Constraint?
    private var titleBottomMargin: Constraint?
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

        titleView.pageUndoManager = content.undoManager
        titleView.onBeginEditing = content.onTitleBegin
        titleView.onChange = content.onTitleChange
        titleView.onReturn = content.onTitleReturn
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
        chipsView.onSkipLatestOccurrence = content.onSkipLatestOccurrence
        chipsView.configure(values: content.attributeValues, context: content.attributeContext)

        if let timerKind = content.timerKind {
            timerButton.configure(kind: timerKind, taskTitle: content.title, style: .prominent)
            timerButton.onTap = content.onTimerTap
            timerButton.onStartAlongside = content.onStartAlongside
            if let startedAt = content.runningSince {
                elapsedLabel.configure(startedAt: startedAt, endedAt: nil)
                setArranged([timerButton, elapsedLabel], in: timerRow)
            } else {
                elapsedLabel.stop()
                setArranged([timerButton], in: timerRow)
            }
        } else {
            elapsedLabel.stop()
            timerButton.onTap = nil
            setArranged([], in: timerRow)
        }

        notesView.pageUndoManager = content.undoManager
        notesView.onBeginEditing = content.onNotesBegin
        notesView.onChange = content.onNotesChange
        notesView.onEndEditing = content.onNotesEnd
        notesView.apply(
            text: content.notes,
            font: .preferredFont(forTextStyle: .body),
            color: .secondaryLabel,
            struckThrough: false
        )

        var arranged: [UIView] = [titleContainer, chipsView]
        if content.timerKind != nil { arranged.append(timerContainer) }
        if content.showsNotes { arranged.append(notesContainer) }
        arranged.append(separatorContainer)
        setArranged(arranged, in: stack)
        updateMetrics()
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

        titleContainer.addSubview(completionButton)
        titleContainer.addSubview(titleView)
        titleContainer.addSubview(symbolButton)

        completionButton.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(12)
            completionCenterY = make.centerY.equalTo(titleView.snp.top).constraint
            make.bottom.lessThanOrEqualToSuperview()
        }
        symbolButton.snp.makeConstraints { make in
            make.trailing.equalToSuperview().inset(12)
            make.top.greaterThanOrEqualToSuperview()
            make.centerY.equalTo(completionButton).priority(.high)
            make.bottom.lessThanOrEqualToSuperview()
        }
        titleView.snp.makeConstraints { make in
            titleTopMargin = make.top.equalToSuperview().offset(8).constraint
            titleBottomMargin = make.bottom.equalToSuperview().inset(6).constraint
            make.leading.equalTo(completionButton.snp.trailing).offset(4)
            make.trailing.equalTo(symbolButton.snp.leading).offset(-8)
        }

        chipsView.contentInsets = .init(top: 6, leading: 16, bottom: 6, trailing: 16)

        elapsedLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        elapsedLabel.textColor = .systemRed
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)

        timerRow.spacing = 12
        timerRow.alignment = .center
        timerContainer.addSubview(timerRow)
        timerRow.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview().inset(4)
            make.leading.equalToSuperview().offset(16)
            make.trailing.lessThanOrEqualToSuperview().inset(16)
        }

        notesView.isSingleParagraph = false
        notesView.placeholder = AppStrings.localized("project.notes.placeholder")
        notesView.accessibilityLabel = AppStrings.localized("editor.task.notes")
        notesView.accessibilityIdentifier = "project.header.notes.field"
        notesView.pin(to: notesContainer, insets: .init(top: 6, leading: 16, bottom: 6, trailing: 16))

        separator.backgroundColor = .separator
        separatorContainer.addSubview(separator)
        separator.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(8)
            make.horizontalEdges.equalToSuperview().inset(16)
            make.bottom.equalToSuperview()
            separatorHeight = make.height.equalTo(1 / max(traitCollection.displayScale, 1)).constraint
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
        completionCenterY?.update(offset: floor(lineHeight / 2))

        completionButton.updateTraitsIfNeeded()
        let circleHeight = completionButton.intrinsicContentSize.height
        let verticalMargin = max(6, ceil((circleHeight - lineHeight) / 2))
        titleTopMargin?.update(offset: verticalMargin)
        titleBottomMargin?.update(inset: verticalMargin)

        separatorHeight?.update(offset: 1 / max(traitCollection.displayScale, 1))
    }

    private func setArranged(_ views: [UIView], in target: UIStackView) {
        guard target.arrangedSubviews != views else { return }
        for view in target.arrangedSubviews where !views.contains(view) {
            target.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, view) in views.enumerated() {
            if target.arrangedSubviews.indices.contains(index), target.arrangedSubviews[index] === view { continue }
            target.insertArrangedSubview(view, at: index)
        }
    }
}

/// Self-sizing `UITextView` for header title and notes that shares the page's
/// `UndoManager` and never disturbs IME composition.
final class ProjectHeaderTextView: UITextView, UITextViewDelegate {
    weak var pageUndoManager: UndoManager?

    var isSingleParagraph = false
    var onBeginEditing: (() -> Void)?
    var onChange: ((String) -> Void)?
    var onReturn: (() -> Void)?
    var onEndEditing: (() -> Void)?

    var placeholder: String? {
        didSet { placeholderLabel.text = placeholder; updatePlaceholderVisibility() }
    }

    private let placeholderLabel = UILabel()
    private var appliedStyle: (font: UIFont, color: UIColor, struck: Bool)?

    override var undoManager: UndoManager? { pageUndoManager ?? super.undoManager }

    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        isScrollEnabled = false
        scrollsToTop = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        adjustsFontForContentSizeCategory = true
        smartDashesType = .no
        smartQuotesType = .no
        delegate = self

        placeholderLabel.textColor = .tertiaryLabel
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.adjustsFontForContentSizeCategory = true
        addSubview(placeholderLabel)
        placeholderLabel.snp.makeConstraints { $0.top.horizontalEdges.equalToSuperview() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func apply(text value: String, font: UIFont, color: UIColor, struckThrough: Bool) {
        placeholderLabel.font = font
        guard markedTextRange == nil else { return }
        if isFirstResponder {
            // Never overwrite active typing; only update style if font changed.
            if appliedStyle?.font != font {
                appliedStyle = (font, color, struckThrough)
                self.font = font
            }
            updatePlaceholderVisibility()
            return
        }

        let styleSame = appliedStyle?.font == font
            && appliedStyle?.color == color
            && appliedStyle?.struck == struckThrough
        let textChanged = text != value
        guard textChanged || !styleSame else {
            updatePlaceholderVisibility()
            return
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .strikethroughStyle: struckThrough ? NSUnderlineStyle.single.rawValue : 0,
        ]
        appliedStyle = (font, color, struckThrough)
        attributedText = NSAttributedString(string: value, attributes: attributes)
        typingAttributes = attributes
        updatePlaceholderVisibility()
    }

    private func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty || markedTextRange != nil || placeholder == nil
    }

    func textViewDidBeginEditing(_: UITextView) {
        onBeginEditing?()
    }

    func textView(_: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
        guard markedTextRange == nil, isSingleParagraph,
              replacement.contains(where: { $0.isNewline || $0 == "\t" })
        else { return true }
        if replacement == "\n" {
            onReturn?()
            return false
        }
        if replacement == "\t" {
            resignFirstResponder()
            return false
        }
        if let start = position(from: beginningOfDocument, offset: range.location),
           let end = position(from: start, offset: range.length),
           let target = textRange(from: start, to: end)
        {
            replace(target, withText: UserText.singleLine(replacement))
        }
        return false
    }

    func textViewDidChange(_: UITextView) {
        updatePlaceholderVisibility()
        invalidateCellSize()
        revealCaret()
        guard markedTextRange == nil else { return }
        onChange?(text ?? "")
    }

    func textViewDidEndEditing(_: UITextView) {
        onEndEditing?()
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
        titleLabel.attributedText = NSAttributedString(string: content.title, attributes: [
            .font: font,
            .foregroundColor: UIColor.secondaryLabel,
            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
        ])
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
