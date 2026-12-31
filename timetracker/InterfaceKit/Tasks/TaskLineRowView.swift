import SnapKit
import UIKit

/// A task outside of the text of a page, in line with the tasks in it: its circle, its name with
/// what is to be known below, and its timer.
final class TaskLineRowView: UIView {
    struct Content: Hashable {
        let taskID: UUID
        let title: String
        var isRepeating = false
        /// Nil where there is nothing to tick yet.
        let isCompleted: Bool?
        let colorHex: String
        let detail: String
        var isLate = false
        /// A few words before the timer, and how they are read out.
        var note: String?
        var spokenNote: String?
        /// Something below the task is being timed.
        var hasRunningSubtask = false
        var runningSince: Date?
        var timerKind: TaskTimerActionKind?
        /// Whether the row offers to put the task into the text.
        var isInsertable = false
    }

    var onToggle: (() -> Void)?
    var onTimer: (() -> Void)?
    var onInsert: (() -> Void)?

    private let completionButton = CompletionButton(alignment: .leading)
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let textStack = UIStackView()
    private let noteStack = UIStackView()
    private let runningDot = UIImageView(image: UIImage(systemName: "timer.circle.fill"))
    private let noteLabel = UILabel()
    private let elapsedLabel = ElapsedTimeLabel()
    private let insertButton = PressableButton(type: .system)
    private let timerButton = TaskTimerButton()
    private let row = UIStackView()
    private var completionCenterY: Constraint?
    private var rowLeading: Constraint?
    private var shown: Content?
    private var isSelecting = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.showsExpansionTextWhenTruncated = true

        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.adjustsFontForContentSizeCategory = true

        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.isLayoutMarginsRelativeArrangement = true
        textStack.insetsLayoutMarginsFromSafeArea = false
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(detailLabel)
        textStack.isAccessibilityElement = true
        textStack.accessibilityTraits = .button

        runningDot.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        runningDot.adjustsImageSizeForAccessibilityContentSizeCategory = true
        runningDot.tintColor = .systemRed
        noteLabel.font = Theme.font(.subheadline, monospacedDigits: true)
        noteLabel.textColor = .secondaryLabel
        noteLabel.adjustsFontForContentSizeCategory = true
        elapsedLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        elapsedLabel.textColor = Theme.runningTime
        noteStack.spacing = 6
        noteStack.alignment = .center
        for view in [runningDot, noteLabel, elapsedLabel] { noteStack.addArrangedSubview(view) }

        insertButton.configuration = .bare
        insertButton.configuration?.image = UIImage(systemName: "text.badge.plus")
        insertButton.configuration?.baseForegroundColor = .secondaryLabel
        insertButton.configuration?.preferredSymbolConfigurationForImage = .init(textStyle: .body)
        insertButton.maximumContentSizeCategory = IconView.maximumContentSizeCategory
        insertButton.snp.makeConstraints { $0.size.greaterThanOrEqualTo(Theme.minimumTarget) }

        completionButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.onToggle?() }
        insertButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.onInsert?() }
        timerButton.onTap = { [weak self] in self?.onTimer?() }

        for view in [runningDot, noteLabel, elapsedLabel, insertButton] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        for button in [completionButton, insertButton, timerButton] { button.fillsRowHeight = true }
        for view in [textStack, noteStack, insertButton, timerButton] { row.addArrangedSubview(view) }
        row.alignment = .top
        addSubview(completionButton)
        addSubview(row)

        // In line with the title, like the buttons after it.
        noteStack.snp.makeConstraints { $0.height.greaterThanOrEqualTo(Theme.minimumTarget).priority(.high) }
        completionButton.snp.makeConstraints { make in
            make.leading.equalToSuperview()
            completionCenterY = make.centerY.equalTo(titleLabel.snp.top).constraint
            make.bottom.lessThanOrEqualToSuperview()
        }
        row.snp.makeConstraints { make in
            make.top.trailing.bottom.equalToSuperview()
            rowLeading = make.leading.equalToSuperview().constraint
        }

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.updateForContentSize()
            if let shown = view.shown { view.showTitle(shown) }
        }
        updateForContentSize()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// While rows are selected, the list has a circle of its own in the place of this one. No row
    /// changes its height then: the fingers that drag over the rows must find them where they were.
    func configure(_ content: Content, isSelecting: Bool = false) {
        let isSame = shown?.taskID == content.taskID
        shown = content
        self.isSelecting = isSelecting

        completionButton.configure(
            isCompleted: content.isCompleted == true,
            colorHex: content.colorHex,
            animated: isSame && window != nil
        )
        completionButton.accessibilityLabel = content.title
        for view in [completionButton, insertButton, timerButton] {
            let isShown = isSelecting == false && (view !== completionButton || content.isCompleted != nil)
            view.alpha = isShown ? 1 : 0
            view.isUserInteractionEnabled = isShown
        }

        showTitle(content)
        detailLabel.text = content.detail
        detailLabel.textColor = content.isLate ? .systemRed : .secondaryLabel
        detailLabel.hide(when: content.detail.isEmpty)
        runningDot.hide(when: content.hasRunningSubtask == false)
        noteLabel.text = content.note
        noteLabel.hide(when: content.note == nil)
        if let start = content.runningSince { elapsedLabel.configure(startedAt: start, endedAt: nil) } else { elapsedLabel.stop() }
        elapsedLabel.hide(when: content.runningSince == nil)
        noteStack.hide(when: noteStack.arrangedSubviews.allSatisfy(\.isHidden))
        insertButton.hide(when: content.isInsertable == false)
        insertButton.accessibilityLabel = String(format: AppStrings.localized("today.also.insertFormat"), content.title)
        timerButton.hide(when: content.timerKind == nil)
        if let kind = content.timerKind { timerButton.configure(kind: kind, taskTitle: content.title, style: .quiet) }

        textStack.accessibilityLabel = content.title
        textStack.accessibilityValueBlock = { [weak self] in
            ListFormatter.localizedString(byJoining: [
                content.isRepeating ? AppStrings.localized("task.recurrence.row.generated") : nil,
                content.detail.nilIfEmpty, content.spokenNote ?? content.note,
                content.hasRunningSubtask || content.runningSince != nil ? AppStrings.running : nil,
                content.runningSince == nil ? nil : self?.elapsedLabel.text,
            ].compactMap(\.self))
        }
        updateForContentSize()
    }

    private func showTitle(_ content: Content) {
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        let title = NSMutableAttributedString(
            attributedString: .strikethrough(content.title, completed: content.isCompleted == true, font: font)
        )
        if content.isRepeating, let image = UIImage(systemName: "repeat") {
            title.append(NSAttributedString(string: " ", attributes: [.font: font]))
            // The symbol takes its size from the font, as a letter does.
            let symbol = NSMutableAttributedString(attachment: NSTextAttachment(image: image))
            symbol.addAttributes([
                .font: UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection),
                .foregroundColor: UIColor.secondaryLabel,
            ], range: NSRange(location: 0, length: symbol.length))
            title.append(symbol)
        }
        titleLabel.attributedText = title
    }

    private func updateForContentSize() {
        let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleLabel.numberOfLines = isAX ? 0 : 2
        if isSelecting, isAX == false, titleLabel.bounds.height > 0, titleLabel.bounds.height < titleLabel.font.lineHeight * 1.5 {
            titleLabel.numberOfLines = 1
        }
        detailLabel.numberOfLines = isAX ? 0 : 1
        // Large words beside the title would leave it no width.
        if isAX, noteStack.superview !== textStack {
            textStack.addArrangedSubview(noteStack)
        } else if isAX == false, noteStack.superview !== row {
            row.insertArrangedSubview(noteStack, at: 1)
        }
        textStack.alignment = isAX ? .leading : .fill
        let lineH = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
        completionCenterY?.update(offset: floor(lineH / 2))
        completionButton.updateTraitsIfNeeded()
        let circle = completionButton.intrinsicContentSize
        rowLeading?.update(offset: isSelecting ? CompletionButton.leadingInset : circle.width + 4)
        let margin = max(4, floor((circle.height - lineH) / 2))
        textStack.directionalLayoutMargins = .init(top: margin, leading: 0, bottom: margin, trailing: 4)
    }
}

extension TaskLineRowView: TrailingButtons {
    var trailingButtons: [UIControl] { isSelecting ? [] : [insertButton, timerButton] }
}
