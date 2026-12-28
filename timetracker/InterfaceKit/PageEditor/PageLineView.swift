import SnapKit
import UIKit

/// Content view for one `PageEditorLine` inside `ViewConfiguration<PageLineView>`.
final class PageLineView: UIView {
    let textView = PageTextView()

    private let eyebrowContainer = UIView()
    private let completionSlot = UIView()
    private let completionButton = CompletionButton()
    private let detailsLabel = UILabel()
    private let reasonLabel = UILabel()
    private let prominentTimerButton = TaskTimerButton()
    private let swapButton = PressableButton(type: .system)
    private let nextActionsRow = UIStackView()
    private let nextActionsContainer = UIStackView()
    private let elapsedLabel = ElapsedTimeLabel()
    private let compactTimerButton = TaskTimerButton()
    private let trailingTimerStack = UIStackView()
    private let textColumn = UIStackView()
    /// The text and its timer, below each other at the largest text sizes.
    private let contentRow = UIStackView()
    private let mainRow = UIStackView()

    private var completionTop: Constraint?
    private weak var editor: PageEditorViewController?
    private var lineID: UUID?
    private var kind: PageLineKind = .text
    private var isNext = false
    private var hasCompactTimer = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (v: Self, _) in v.updateForContentSize() }
        updateForContentSize()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(
        line: PageEditorLine,
        showPlaceholder: Bool,
        swapOptions: [(id: UUID, title: String)],
        editor: PageEditorViewController
    ) {
        let isSame = lineID == line.id
        lineID = line.id
        kind = line.kind
        self.editor = editor
        let task = line.kind == .task ? line.task : nil
        isNext = task?.isNext == true

        textView.pageUndoManager = editor.undoManager
        if textView.inputAccessoryView !== editor.accessoryToolbar { textView.inputAccessoryView = editor.accessoryToolbar }
        textView.placeholder = showPlaceholder ? AppStrings.localized("page.placeholder.writeSomething") : nil
        let kindKey = switch line.kind { case .heading: "page.toolbar.heading"; case .text: "page.toolbar.text"; case .task: "page.toolbar.task" }
        textView.accessibilityLabel = AppStrings.localized(kindKey)

        let isDone = task?.isCompleted == true
        textView.apply(
            text: line.text, font: font(for: line.kind, isNext: isNext),
            color: isDone ? .secondaryLabel : .label, struckThrough: isDone
        )
        eyebrowContainer.isHidden = !isNext
        completionSlot.isHidden = line.kind != .task
        if line.kind == .task {
            completionButton.configure(isCompleted: isDone, colorHex: task?.colorHex ?? ChecklistVisualSanitizer.defaultColor, animated: isSame && window != nil)
            completionButton.accessibilityLabel = line.text.isEmpty ? AppStrings.localized("editor.checklist.completionControl") : line.text
        }
        let details = task?.details.joined(separator: " · ") ?? ""
        detailsLabel.text = details; detailsLabel.isHidden = details.isEmpty
        let reason = task?.reason ?? ""
        reasonLabel.text = reason; reasonLabel.isHidden = reason.isEmpty
        reasonLabel.font = .preferredFont(forTextStyle: isNext ? .subheadline : .footnote)
        if let startedAt = task?.runningSince, task?.timerKind != nil {
            elapsedLabel.configure(startedAt: startedAt, endedAt: nil); elapsedLabel.isHidden = false
        } else {
            elapsedLabel.stop(); elapsedLabel.isHidden = true
        }

        if isNext, let task, let timerKind = task.timerKind {
            prominentTimerButton.configure(kind: timerKind, taskTitle: line.text, style: .prominent)
            prominentTimerButton.accessibilityIdentifier = task.runningIdentifier ?? "home.nextUp.timer"
            if elapsedLabel.superview !== nextActionsRow { nextActionsRow.insertArrangedSubview(elapsedLabel, at: 1) }
            swapButton.isHidden = swapOptions.isEmpty
            swapButton.menu = swapOptions.isEmpty ? nil : UIMenu(children: swapOptions.map { opt in
                UIAction(title: opt.title) { [weak self] _ in
                    if let id = self?.lineID { self?.editor?.commit { $0.moving(lineID: opt.id, before: id) } }
                }
            })
            nextActionsContainer.isHidden = false
            hasCompactTimer = false
        } else {
            nextActionsContainer.isHidden = true
            swapButton.menu = nil
            if let task, let timerKind = task.timerKind {
                hasCompactTimer = true
                compactTimerButton.configure(kind: timerKind, taskTitle: line.text, style: .iconOnly)
                compactTimerButton.accessibilityIdentifier = task.runningIdentifier
                if elapsedLabel.superview !== trailingTimerStack { trailingTimerStack.insertArrangedSubview(elapsedLabel, at: 0) }
            } else {
                hasCompactTimer = false
            }
        }
        updateForContentSize()
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard !textView.isFirstResponder else { return }
        textView.becomeFirstResponder()
        textView.placeCaret(at: gesture.location(in: textView))
    }

    private func setUp() {
        let eyebrow = UILabel()
        eyebrow.text = AppStrings.localized("page.nextUp.badge")
        eyebrow.font = Theme.font(.caption1, weight: .semibold)
        eyebrow.textColor = UIColor(resource: .accent)
        eyebrow.adjustsFontForContentSizeCategory = true
        eyebrow.numberOfLines = 0
        eyebrowContainer.addSubview(eyebrow)

        for label in [detailsLabel, reasonLabel] {
            label.font = .preferredFont(forTextStyle: .footnote)
            label.textColor = .secondaryLabel
            label.adjustsFontForContentSizeCategory = true
        }
        elapsedLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        elapsedLabel.textColor = .systemRed
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)

        var swap = UIButton.Configuration.gray()
        swap.cornerStyle = .capsule
        swap.title = AppStrings.localized("page.menu.swapNextUp")
        swap.image = UIImage(systemName: "chevron.up.chevron.down")
        swap.imagePlacement = .trailing; swap.imagePadding = 5
        swap.contentInsets = .init(top: 10, leading: 14, bottom: 10, trailing: 14)
        swap.baseForegroundColor = .label
        swap.preferredSymbolConfigurationForImage = .init(textStyle: .caption2, scale: .small)
        swap.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var o = $0; o.font = Theme.font(.subheadline, weight: .medium); return o }
        swapButton.configuration = swap
        swapButton.showsMenuAsPrimaryAction = true
        swapButton.accessibilityIdentifier = "home.nextUp.swap"
        swapButton.setContentHuggingPriority(.required, for: .horizontal)
        swapButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        swapButton.snp.makeConstraints { $0.height.greaterThanOrEqualTo(Theme.minimumTarget) }

        completionButton.onlyAction(for: .primaryActionTriggered) { [weak self] in if let id = self?.lineID { self?.editor?.performOnLine(id) { $0.toggleCompletion($1) } } }
        let onTimer: () -> Void = { [weak self] in if let id = self?.lineID { self?.editor?.performOnLine(id) { $0.toggleTimer($1) } } }
        prominentTimerButton.onTap = onTimer; compactTimerButton.onTap = onTimer
        textView.onBeginEditing = { [weak self] in if let id = self?.lineID { self?.editor?.didBeginEditing(id) } }
        textView.onChange = { [weak self] t in if let id = self?.lineID { self?.editor?.didChangeText(t, for: id) } }
        textView.onReturn = { [weak self] r in if let id = self?.lineID { self?.editor?.didReturn(on: id, range: r) } }
        textView.onPasteLines = { [weak self] p, r in if let id = self?.lineID { self?.editor?.didPaste(p, into: id, range: r) } }
        textView.onBackspaceAtStart = { [weak self] in if let id = self?.lineID { self?.editor?.didBackspaceAtStart(on: id) } }
        textView.onEndEditing = { [weak self] in if let id = self?.lineID { self?.editor?.didEndEditing(id) } }

        completionSlot.addSubview(completionButton)
        completionButton.setContentHuggingPriority(.required, for: .horizontal)
        completionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        completionButton.snp.makeConstraints { make in
            make.horizontalEdges.equalToSuperview()
            completionTop = make.top.equalToSuperview().constraint
            make.bottom.lessThanOrEqualToSuperview()
        }

        nextActionsRow.spacing = 10
        [prominentTimerButton, swapButton].forEach(nextActionsRow.addArrangedSubview)
        nextActionsContainer.axis = .vertical; nextActionsContainer.alignment = .leading
        nextActionsContainer.addArrangedSubview(nextActionsRow)
        nextActionsContainer.isLayoutMarginsRelativeArrangement = true; nextActionsContainer.insetsLayoutMarginsFromSafeArea = false
        nextActionsContainer.directionalLayoutMargins = .init(top: 8, leading: 0, bottom: 0, trailing: 0)

        trailingTimerStack.spacing = 6; trailingTimerStack.alignment = .center
        trailingTimerStack.setContentHuggingPriority(.required, for: .horizontal)
        trailingTimerStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        trailingTimerStack.addArrangedSubview(compactTimerButton)

        textColumn.axis = .vertical; textColumn.spacing = 4
        textColumn.isLayoutMarginsRelativeArrangement = true; textColumn.insetsLayoutMarginsFromSafeArea = false
        [textView, detailsLabel, reasonLabel, nextActionsContainer].forEach(textColumn.addArrangedSubview)

        contentRow.spacing = 4
        [textColumn, trailingTimerStack].forEach(contentRow.addArrangedSubview)
        textColumn.snp.makeConstraints { $0.trailing.equalToSuperview().priority(.high) }

        mainRow.alignment = .top; mainRow.spacing = 4
        [completionSlot, contentRow].forEach(mainRow.addArrangedSubview)

        let outer = UIStackView(arrangedSubviews: [eyebrowContainer, mainRow])
        outer.axis = .vertical; outer.spacing = 2
        outer.pin(to: self)

        eyebrow.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.leading.equalTo(textColumn.snp.leading).priority(.high)
            make.trailing.lessThanOrEqualToSuperview()
        }
    }

    private func updateForContentSize() {
        let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        detailsLabel.numberOfLines = (isNext || isAX) ? 0 : 2
        reasonLabel.numberOfLines = (isNext || isAX) ? 0 : 1
        nextActionsRow.axis = isAX ? .vertical : .horizontal
        nextActionsRow.alignment = isAX ? .leading : .center

        contentRow.axis = isAX ? .vertical : .horizontal
        contentRow.alignment = isAX ? .leading : .top
        trailingTimerStack.isHidden = !hasCompactTimer

        if kind == .task {
            completionButton.updateTraitsIfNeeded()
            let lineH = font(for: .task, isNext: isNext).lineHeight
            let circleH = completionButton.intrinsicContentSize.height
            textColumn.directionalLayoutMargins = .init(top: max(0, floor((circleH - lineH) / 2)), leading: 0, bottom: 0, trailing: 0)
            completionTop?.update(offset: max(0, floor((lineH - circleH) / 2)))
        } else {
            textColumn.directionalLayoutMargins = .zero
            completionTop?.update(offset: 0)
        }
    }

    private func font(for kind: PageLineKind, isNext: Bool) -> UIFont {
        switch kind {
        case .heading: Theme.font(.title3, weight: .bold)
        case .text: Theme.font(.body)
        case .task: isNext ? Theme.font(.headline, weight: .semibold) : Theme.font(.body)
        }
    }
}
