import SnapKit
import UIKit

/// Content view for one `PageEditorLine` inside `ViewConfiguration<PageLineView>`.
/// Arranged subviews are added/removed rather than toggled with `isHidden` so
/// `UIStackView` never retains stale zero-width constraints across animations.
final class PageLineView: UIView {
    let textView = PageTextView()

    private let completionButton = CompletionButton()
    private let eyebrowLabel = UILabel()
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
    /// Text column and (for normal task rows) the timer controls.
    private let contentRow = UIStackView()

    private var completionCenterY: Constraint?
    private var completionBottom: Constraint?
    private var contentLeading: Constraint?
    private var textColumnFullWidth: Constraint?

    private weak var editor: PageEditorViewController?
    private var lineID: UUID?
    private var kind: PageLineKind = .text
    private var isNext = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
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

        completionButton.isHidden = line.kind != .task
        if line.kind == .task {
            completionButton.configure(
                isCompleted: isDone, colorHex: task?.colorHex ?? ChecklistVisualSanitizer.defaultColor,
                animated: isSame && window != nil
            )
            completionButton.accessibilityLabel = line.text.isEmpty ? AppStrings.localized("editor.checklist.completionControl") : line.text
        }

        let isRunning = task?.runningSince != nil
        eyebrowLabel.text = isRunning ? AppStrings.running : AppStrings.localized("page.nextUp.badge")
        eyebrowLabel.textColor = isRunning ? .systemRed : UIColor(resource: .accent)

        let details = task?.details.joined(separator: " · ") ?? ""
        detailsLabel.text = details
        let reason = task?.reason ?? ""
        reasonLabel.text = reason
        reasonLabel.font = .preferredFont(forTextStyle: isNext ? .subheadline : .footnote)

        if let startedAt = task?.runningSince, task?.timerKind != nil {
            elapsedLabel.configure(startedAt: startedAt, endedAt: nil)
        } else {
            elapsedLabel.stop()
        }

        var showNextActions = false
        var showCompactTimer = false
        if isNext, let task, let timerKind = task.timerKind {
            showNextActions = true
            setArranged([], in: trailingTimerStack)
            prominentTimerButton.configure(kind: timerKind, taskTitle: line.text, style: .prominent)
            prominentTimerButton.accessibilityIdentifier = task.runningIdentifier ?? "home.nextUp.timer"
            swapButton.menu = swapOptions.isEmpty ? nil : UIMenu(children: swapOptions.map { opt in
                UIAction(title: opt.title) { [weak self] _ in
                    if let id = self?.lineID { self?.editor?.swapNext(currentID: id, with: opt.id) }
                }
            })
            var actions: [UIView] = [prominentTimerButton]
            if task.runningSince != nil { actions.append(elapsedLabel) }
            if !swapOptions.isEmpty { actions.append(swapButton) }
            setArranged(actions, in: nextActionsRow)
        } else {
            setArranged([], in: nextActionsRow)
            swapButton.menu = nil
            if let task, let timerKind = task.timerKind {
                showCompactTimer = true
                compactTimerButton.configure(kind: timerKind, taskTitle: line.text, style: .quiet)
                compactTimerButton.accessibilityIdentifier = task.runningIdentifier
                let items: [UIView] = task.runningSince != nil ? [elapsedLabel, compactTimerButton] : [compactTimerButton]
                setArranged(items, in: trailingTimerStack)
            } else {
                setArranged([], in: trailingTimerStack)
            }
        }

        var columnViews: [UIView] = []
        if isNext { columnViews.append(eyebrowLabel) }
        columnViews.append(textView)
        if !details.isEmpty { columnViews.append(detailsLabel) }
        if !reason.isEmpty { columnViews.append(reasonLabel) }
        if showNextActions { columnViews.append(nextActionsContainer) }
        setArranged(columnViews, in: textColumn)

        setArranged(showCompactTimer ? [textColumn, trailingTimerStack] : [textColumn], in: contentRow)
        updateForContentSize()
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: textView)
        if textView.isFirstResponder {
            guard !textView.bounds.contains(point) else { return }
            textView.placeCaret(at: point)
            return
        }
        textView.becomeFirstResponder()
        textView.placeCaret(at: point)
    }

    private func setArranged(_ views: [UIView], in stack: UIStackView) {
        guard stack.arrangedSubviews != views else { return }
        for view in stack.arrangedSubviews where !views.contains(view) {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, view) in views.enumerated() {
            if stack.arrangedSubviews.indices.contains(index), stack.arrangedSubviews[index] === view { continue }
            stack.insertArrangedSubview(view, at: index)
        }
    }

    private func setUp() {
        eyebrowLabel.font = Theme.font(.caption1, weight: .semibold)
        eyebrowLabel.adjustsFontForContentSizeCategory = true
        eyebrowLabel.numberOfLines = 0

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

        nextActionsRow.spacing = 10
        nextActionsContainer.axis = .vertical; nextActionsContainer.alignment = .leading
        nextActionsContainer.isLayoutMarginsRelativeArrangement = true; nextActionsContainer.insetsLayoutMarginsFromSafeArea = false
        nextActionsContainer.directionalLayoutMargins = .init(top: 8, leading: 0, bottom: 0, trailing: 0)
        nextActionsContainer.addArrangedSubview(nextActionsRow)

        trailingTimerStack.spacing = 6; trailingTimerStack.alignment = .center
        trailingTimerStack.setContentHuggingPriority(.required, for: .horizontal)
        trailingTimerStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        textColumn.axis = .vertical; textColumn.spacing = 4
        textColumn.isLayoutMarginsRelativeArrangement = true; textColumn.insetsLayoutMarginsFromSafeArea = false
        textColumn.addArrangedSubview(textView)

        contentRow.spacing = 4
        contentRow.addArrangedSubview(textColumn)

        addSubview(completionButton)
        addSubview(contentRow)

        contentRow.snp.makeConstraints { make in
            make.top.trailing.bottom.equalToSuperview()
            contentLeading = make.leading.equalToSuperview().constraint
        }
        textColumn.snp.makeConstraints { make in
            textColumnFullWidth = make.width.equalTo(contentRow).constraint
        }
        textColumnFullWidth?.deactivate()

        completionButton.snp.makeConstraints { make in
            make.leading.equalToSuperview()
            completionCenterY = make.centerY.equalTo(textView.snp.top).constraint
            completionBottom = make.bottom.lessThanOrEqualToSuperview().constraint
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
        if isAX { textColumnFullWidth?.activate() } else { textColumnFullWidth?.deactivate() }

        let lineH = font(for: kind, isNext: isNext).lineHeight
        completionCenterY?.update(offset: floor(lineH / 2))

        if kind == .task {
            completionButton.updateTraitsIfNeeded()
            let circle = completionButton.intrinsicContentSize
            contentLeading?.update(offset: circle.width + 4)
            completionBottom?.activate()
            let margin = isNext ? 0 : max(0, floor((circle.height - lineH) / 2))
            textColumn.directionalLayoutMargins = .init(top: margin, leading: 0, bottom: margin, trailing: 0)
        } else {
            contentLeading?.update(offset: 0)
            completionBottom?.deactivate()
            textColumn.directionalLayoutMargins = .zero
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
