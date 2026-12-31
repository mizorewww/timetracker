import UIKit

/// Everything a task row shows. Only `identity` is required.
struct TaskRowContent: Hashable {
    enum Disclosure: Hashable {
        /// No chevron and no space for one.
        case none
        /// A childless row, aligned with its expandable siblings.
        case leaf
        case collapsed
        case expanded

        init(hasChildren: Bool, isExpanded: Bool) {
            self = hasChildren ? (isExpanded ? .expanded : .collapsed) : .leaf
        }
    }

    struct Timer: Hashable {
        let kind: TaskTimerActionKind
        var isEnabled = true
    }

    struct Note: Hashable {
        let symbol: String
        let text: String

        /// Shows the symbol before the text, in the color of the label.
        var attributedText: NSAttributedString {
            let line = NSMutableAttributedString()
            line.append(symbol: symbol, tint: .secondaryLabel)
            line.append(NSAttributedString(string: " " + text))
            return line
        }
    }

    struct Quantity: Hashable {
        let text: String
        var isReached = false
    }

    let identity: TaskIdentityPresentation
    /// `.standard` adds the parent path below the title.
    var context = TaskIdentityPresentation.Context.standard
    var depth = 0
    var disclosure = Disclosure.none
    /// Where a tap on the row chooses the task, the chevron keeps to the other end.
    var isDisclosureTrailing = false
    var checklist: ChecklistProgress?
    /// Optional compact trailing label used by the sidebar (e.g. "3/8"
    /// subtask count or completion date), never truncated.
    var trailingCaption: String?
    var workedSeconds: Int?
    var isRunning = false
    /// Shows a checkmark: the row is the picker's current choice.
    var isChosen = false
    /// The task is open beside the list. The list highlights the row; this
    /// tells VoiceOver.
    var isOpen = false
    var isEnabled = true
    /// Whether the row does something when tapped; tells VoiceOver.
    var isButton = true
    /// Facts on a last line, such as recurrence and quantity progress. The
    /// sidebar shows only the symbol of the note.
    var note: Note?
    var quantity: Quantity?
    var timer: Timer?
    /// Counts up from here, before the timer button.
    var runningSince: Date?
    /// Its timer was stopped a moment ago. Says so in the place of the time.
    var isStopped = false
    var summaryIdentifier: String?
    /// Read after the title. Defaults to the visible facts.
    var accessibilityValue: String?
    var accessibilityHint: String?

    mutating func setTimer(_ segment: TimeSegment) {
        runningSince = segment.endedAt == nil ? segment.startedAt : nil
        isStopped = segment.endedAt != nil
    }
}

extension Int {
    /// Seconds that were tracked, with a word that says so.
    var workedTimeText: String {
        String(format: AppStrings.localized("tasks.workedFormat"), DurationFormatter.compact(self))
    }
}

extension ChecklistProgress {
    var spokenLabel: String {
        String(format: AppStrings.localized("checklist.progressFormat"), completedCount, totalCount)
    }
}

extension ListRow {
    /// A task row. `actions` feeds its context menu, swipes and VoiceOver.
    static func task(
        _ content: TaskRowContent,
        id: String? = nil,
        style: TaskRowView.Style = .list,
        identifier: String? = nil,
        minimumHeight: CGFloat = Theme.minimumTarget,
        actions: TaskActions? = nil,
        onToggleExpansion: (() -> Void)? = nil,
        onTimer: (() -> Void)? = nil,
        onSelect: (() -> Void)? = nil
    ) -> ListRow {
        var content = content
        content.isButton = onSelect != nil
        let leadingSwipe = [actions?.timer, actions?.subtask].compactMap(\.self)
        let trailingSwipe = [actions?.archive].compactMap(\.self).filter(\.isEnabled)
        var row = ListRow(
            id: id ?? content.identity.id.uuidString,
            content: [AnyHashable(content), (leadingSwipe + trailingSwipe).map(\.title)],
            configuration: { _ in
                ViewConfiguration<TaskRowView>(
                    insets: .init(
                        top: style == .list ? 9 : 0,
                        leading: content.disclosure == .none || content.isDisclosureTrailing ? 16 : 2,
                        bottom: style == .list ? 9 : 0,
                        trailing: content.timer == nil && content.isDisclosureTrailing == false ? 16 : 8
                    ),
                    minimumHeight: minimumHeight,
                    make: { TaskRowView(style: style) },
                    update: { view in
                        view.configure(content)
                        view.onToggleExpansion = onToggleExpansion
                        view.onTimer = onTimer
                    }
                )
            },
            identifier: identifier,
            indentationLevel: min(content.depth, 6) * (style == .list ? 2 : 1),
            onSelect: content.isEnabled ? onSelect : nil
        )
        if content.isChosen { row.accessories = [.checkmark()] }
        row.menu = actions?.menu ?? []
        row.leadingSwipe = leadingSwipe
        row.trailingSwipe = trailingSwipe
        return row
    }
}

/// Icon, title, path, progress, worked time and state of a task, with an
/// optional tree chevron before it and timer button after it.
final class TaskRowView: UIView {
    enum Style {
        /// Path and progress below the title, time at the trailing edge or, in
        /// a narrow list, beside the progress.
        case list
        /// One line, for the sidebar.
        case sidebar
    }

    var onToggleExpansion: (() -> Void)?
    var onTimer: (() -> Void)?

    private let style: Style
    private let disclosure = TreeDisclosureButton()
    private let disclosureSlot = UIView()
    private let icon: IconView
    private let titleLabel = UILabel()
    private let pathLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let rollingProgress = RollingLabel()
    private let runningIcon = UIImageView(image: UIImage(systemName: "timer.circle.fill"))
    private let rollingWorked = RollingLabel()
    private let factsLabel = UILabel()
    private let noteIcon = UIImageView()
    private let elapsedLabel = ElapsedTimeLabel()
    private let timerButton = TaskTimerButton()
    private let progressStack = UIStackView()
    private let statusStack = UIStackView()
    private let detailSpacer = UIView()
    private let detailLine = UIStackView()
    private let texts = UIStackView()
    private let summary = UIStackView()
    private let row = UIStackView()
    private var shown: TaskRowContent?
    private var progressLabel: UILabel {
        rollingProgress.label
    }

    private var workedLabel: UILabel {
        rollingWorked.label
    }

    init(style: Style) {
        self.style = style
        icon = IconView(style == .list ? .title3 : .callout)
        super.init(frame: .zero)
        setUpLabels()
        setUpStacks()
        disclosure.addAction(UIAction { [weak self] _ in self?.onToggleExpansion?() }, for: .primaryActionTriggered)
        timerButton.onTap = { [weak self] in self?.onTimer?() }
        registerForTraitChanges(
            [UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self]
        ) { (view: Self, _) in
            view.updateForTraits()
        }
        updateForTraits()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// A change to the task already shown moves within the row; another task's
    /// content replaces it at once.
    func configure(_ content: TaskRowContent) {
        let previous = shown
        guard content != previous else { return }
        shown = content
        if previous?.identity.id == content.identity.id {
            Motion.animate(self) { self.show(content, previous: previous) }
        } else {
            UIView.performWithoutAnimation { show(content, previous: nil) }
        }
    }

    private func show(_ content: TaskRowContent, previous: TaskRowContent?) {
        let text = content.identity.text(for: content.context)
        let hasChildren = content.disclosure == .collapsed || content.disclosure == .expanded
        row.insertArrangedSubview(disclosureSlot, at: content.isDisclosureTrailing ? row.arrangedSubviews.count - 1 : 0)
        disclosureSlot.hide(when: content.disclosure == .none || content.isDisclosureTrailing && hasChildren == false)
        disclosure.hide(when: hasChildren == false)
        disclosure.configure(
            isExpanded: content.disclosure == .expanded,
            taskTitle: content.identity.title,
            animated: previous != nil
        )

        icon.configure(content.identity.visual)
        titleLabel.text = text.primary
        pathLabel.text = text.secondary
        pathLabel.hide(when: text.secondary == nil)

        progressBar.hide(when: style == .sidebar || content.trailingCaption != nil)
        if let caption = content.trailingCaption {
            progressLabel.text = caption
        } else if let checklist = content.checklist {
            progressBar.setProgress(Float(checklist.fraction), animated: previous != nil)
            progressBar.progressTintColor = UIColor.task(hex: content.identity.visual.colorHex)
            progressLabel.setText(
                style == .sidebar ? checklist.label : Self.progressText(checklist),
                isIncrease: checklist.completedCount >= previous?.checklist?.completedCount ?? 0,
                animated: previous != nil
            )
        }
        if let workedSeconds = content.workedSeconds {
            workedLabel.setText(
                workedSeconds.workedTimeText,
                isIncrease: workedSeconds >= previous?.workedSeconds ?? 0,
                animated: previous != nil
            )
        }
        noteIcon.image = content.note.flatMap { UIImage(systemName: $0.symbol) }
        noteIcon.hide(when: content.note == nil)
        reveal(progressStack, content.trailingCaption != nil || content.checklist != nil)
        reveal(runningIcon, content.isRunning)
        reveal(rollingWorked, content.workedSeconds != nil)
        reveal(statusStack, content.isRunning || content.workedSeconds != nil)
        updateDetailLine()
        updateFacts()

        if let start = content.runningSince {
            elapsedLabel.configure(startedAt: start, endedAt: nil)
        } else {
            elapsedLabel.stop()
            if content.isStopped { elapsedLabel.text = AppStrings.localized("timer.stopped") }
        }
        elapsedLabel.font = content.isStopped ? .preferredFont(forTextStyle: .subheadline) : Theme.font(.title3, weight: .semibold, monospacedDigits: true)
        elapsedLabel.textColor = content.isStopped ? .secondaryLabel : .label
        reveal(elapsedLabel, content.runningSince != nil || content.isStopped)
        if let timer = content.timer {
            timerButton.configure(kind: timer.kind, taskTitle: content.identity.title)
            timerButton.isEnabled = timer.isEnabled
        }
        timerButton.hide(when: content.timer == nil)
        summary.alpha = content.isEnabled ? 1 : 0.45

        summary.accessibilityIdentifier = content.summaryIdentifier
        summary.accessibilityLabel = content.identity.title
        let value = content.accessibilityValue ?? visibleFacts(content, path: text.secondary)
        summary.accessibilityValueBlock = { [weak self] in
            // The time is part of the summary at large text sizes.
            guard let self, elapsedLabel.isDescendant(of: summary), elapsedLabel.isHidden == false else { return value }
            return [value, elapsedLabel.text].compactMap(\.self).joined(separator: ", ")
        }
        summary.accessibilityHint = content.accessibilityHint
        summary.accessibilityTraits = content.isButton ? .button : .none
        if content.isEnabled == false { summary.accessibilityTraits.insert(.notEnabled) }
        if content.isChosen || content.isOpen { summary.accessibilityTraits.insert(.selected) }
    }

    private func reveal(_ view: UIView, _ isVisible: Bool) {
        view.hide(when: isVisible == false)
        view.alpha = isVisible ? 1 : 0
        if view is UIImageView { view.transform = isVisible ? .identity : CGAffineTransform(scaleX: 0.3, y: 0.3) }
    }

    private func visibleFacts(_ content: TaskRowContent, path: String?) -> String {
        ListFormatter.localizedString(byJoining: [
            path,
            content.isRunning ? AppStrings.running : nil,
            content.checklist.map { Self.progressText($0) },
            content.workedSeconds.map(\.workedTimeText),
        ].compactMap(\.self))
    }

    private static func progressText(_ progress: ChecklistProgress) -> String {
        String(
            format: AppStrings.localized("checklist.progressFormat"),
            progress.completedCount,
            progress.totalCount
        )
    }

    // MARK: - Views

    private func setUpLabels() {
        titleLabel.font = Theme.font(.body, weight: style == .list ? .medium : .regular)
        pathLabel.font = .preferredFont(forTextStyle: .caption1)
        pathLabel.numberOfLines = 2
        progressLabel.font = Theme.font(.caption1, monospacedDigits: true)
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        workedLabel.font = Theme.font(.subheadline, monospacedDigits: true)
        for label in [titleLabel, pathLabel, progressLabel, workedLabel] {
            label.adjustsFontForContentSizeCategory = true
        }
        for label in [pathLabel, progressLabel, workedLabel] {
            label.textColor = .secondaryLabel
        }
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [titleLabel, pathLabel, progressLabel, workedLabel] {
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        titleLabel.showsExpansionTextWhenTruncated = true
    }

    private func setUpStacks() {
        // Shrink the bar before truncating the "1/3" progress text when horizontal space is tight.
        let progressWidth = progressBar.widthAnchor.constraint(equalToConstant: 76)
        progressWidth.priority = UILayoutPriority(500)
        progressWidth.isActive = true
        let progressMinWidth = progressBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 20)
        progressMinWidth.priority = UILayoutPriority(740)
        progressMinWidth.isActive = true
        progressBar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        progressBar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progressStack.addArrangedSubviews([progressBar, rollingProgress])
        progressStack.spacing = 7
        progressStack.alignment = .center
        runningIcon.preferredSymbolConfiguration = .init(font: Theme.font(.subheadline, weight: .semibold))
        runningIcon.adjustsImageSizeForAccessibilityContentSizeCategory = true
        runningIcon.tintColor = .systemRed
        runningIcon.setContentHuggingPriority(.required, for: .horizontal)
        statusStack.addArrangedSubviews([runningIcon, rollingWorked])
        statusStack.spacing = 6
        statusStack.alignment = .center
        detailSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        detailSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

        texts.addArrangedSubviews([titleLabel, pathLabel])
        texts.axis = .vertical
        texts.spacing = 4
        texts.alignment = .fill
        if style == .list {
            detailLine.addArrangedSubviews([progressStack, detailSpacer])
            detailLine.spacing = 10
            detailLine.alignment = .center
            texts.addArrangedSubviews([detailLine, factsLabel])
        }

        summary.addArrangedSubviews([icon, texts])
        if style == .sidebar {
            noteIcon.preferredSymbolConfiguration = .init(textStyle: .caption1)
            noteIcon.adjustsImageSizeForAccessibilityContentSizeCategory = true
            noteIcon.tintColor = .secondaryLabel
            noteIcon.setContentHuggingPriority(.required, for: .horizontal)
            summary.addArrangedSubviews([noteIcon, progressStack])
        }
        summary.spacing = 12
        summary.isAccessibilityElement = true

        disclosureSlot.widthAnchor.constraint(equalToConstant: Theme.minimumTarget).isActive = true
        disclosure.translatesAutoresizingMaskIntoConstraints = false
        disclosureSlot.addSubview(disclosure)
        NSLayoutConstraint.activate([
            disclosure.centerXAnchor.constraint(equalTo: disclosureSlot.centerXAnchor),
            disclosure.topAnchor.constraint(equalTo: disclosureSlot.topAnchor),
            disclosure.bottomAnchor.constraint(equalTo: disclosureSlot.bottomAnchor),
        ])

        row.addArrangedSubviews([disclosureSlot, summary, timerButton])
        row.setCustomSpacing(8, after: summary)
        row.pin(to: self)
    }

    private func updateForTraits() {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let isNarrow = style == .list && traitCollection.horizontalSizeClass == .compact
        titleLabel.numberOfLines = isLarge ? 0 : (style == .list ? 2 : 1)
        pathLabel.numberOfLines = isLarge ? 0 : 2
        for label in [titleLabel, pathLabel] {
            label.lineBreakMode = isLarge ? .byWordWrapping : .byTruncatingTail
        }
        for label in [progressLabel, workedLabel] {
            label.numberOfLines = isLarge ? 0 : 1
            label.lineBreakMode = isLarge ? .byWordWrapping : .byTruncatingTail
        }
        let statusPriority: UILayoutPriority = isLarge ? .defaultLow : .required
        for view in [rollingWorked, workedLabel] {
            view.setContentHuggingPriority(statusPriority, for: .horizontal)
            view.setContentCompressionResistancePriority(statusPriority, for: .horizontal)
        }
        let progressHugging: UILayoutPriority = isLarge ? .defaultLow : .required
        let progressCompression: UILayoutPriority = isLarge ? .defaultHigh : .required
        for view in [rollingProgress, progressLabel] {
            view.setContentHuggingPriority(progressHugging, for: .horizontal)
            view.setContentCompressionResistancePriority(progressCompression, for: .horizontal)
        }
        elapsedLabel.setContentHuggingPriority(isLarge ? .defaultLow : .required, for: .horizontal)
        elapsedLabel.setContentCompressionResistancePriority(isLarge ? .defaultHigh : .required, for: .horizontal)
        summary.alignment = isLarge ? .top : .center
        row.alignment = isLarge ? .top : .center
        texts.alignment = .fill
        if isNarrow, isLarge == false {
            detailLine.insertArrangedSubview(statusStack, at: 1)
        } else {
            (isLarge ? texts : summary).move(statusStack)
        }
        updateDetailLine()
        placeElapsedLabel()
        updateFacts()
    }

    /// Before the timer button, or below the texts at accessibility sizes.
    private func placeElapsedLabel() {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        if isLarge { return texts.addArrangedSubview(elapsedLabel) }
        row.move(elapsedLabel, to: 2)
        row.setCustomSpacing(6, after: elapsedLabel)
    }

    private func updateDetailLine() {
        detailLine.hide(when: detailLine.arrangedSubviews.dropLast().allSatisfy(\.isHidden))
    }

    private func updateFacts() {
        let line = NSMutableAttributedString()
        if let note = shown?.note { line.append(note.attributedText) }
        if let quantity = shown?.quantity {
            if line.length > 0 { line.append(NSAttributedString(string: "   ")) }
            if quantity.isReached {
                line.append(symbol: "checkmark.circle.fill", tint: .systemGreen)
                line.append(NSAttributedString(string: " "))
            }
            line.append(NSAttributedString(string: quantity.text))
        }
        factsLabel.hide(when: line.length == 0)
        line.addAttributes(
            [.font: Theme.font(.caption1, monospacedDigits: true), .foregroundColor: UIColor.secondaryLabel],
            range: NSRange(location: 0, length: line.length)
        )
        factsLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 1
        factsLabel.attributedText = line
    }
}

extension TaskRowView: TrailingButtons {
    var trailingButtons: [UIControl] { [timerButton] }
}

private extension NSMutableAttributedString {
    func append(symbol: String, tint: UIColor) {
        let image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)
        )?.withTintColor(tint)
        if let image { append(NSAttributedString(attachment: NSTextAttachment(image: image))) }
    }
}

private extension UIStackView {
    func addArrangedSubviews(_ views: [UIView]) {
        views.forEach(addArrangedSubview)
    }
}

private extension UILabel {
    func setText(_ newText: String, isIncrease: Bool, animated: Bool) {
        if animated { setText(newText, isIncrease: isIncrease) } else { text = newText }
    }
}
