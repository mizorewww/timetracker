import SnapKit
import UIKit

extension ListRow {
    /// The head of the task detail page: symbol, title and timer.
    static func taskIdentity(_ identity: TaskIdentityView.Content) -> ListRow {
        ListRow(id: "identity", configuration: { _ in
            ViewConfiguration<TaskIdentityView>(make: { TaskIdentityView() }) { $0.configure(identity) }
        })
    }
}

final class TaskIdentityView: UIStackView {
    struct Content {
        let visual: TaskVisualPresentation
        let title: String
        let path: String
        /// The state of its focus, or its part in a daily repeat.
        let note: TaskRowContent.Note?
        /// Counts up from here, before the button.
        let runningSince: Date?
        /// Nil hides the button.
        let timer: (kind: TaskTimerActionKind, style: TaskTimerButton.Style)?
        let onTitleChange: (String) -> Void
        let onTitleEnd: () -> Void
        let onSymbol: () -> Void
        let onTimer: () -> Void
    }

    private let symbolButton = PressableButton()
    private let tile = IconTileView(size: 44)
    private let titleView = FormTextView()
    private let pathLabel = UILabel()
    private let noteLabel = UILabel()
    private let elapsedLabel = ElapsedTimeLabel()
    private let timerButton = TaskTimerButton()
    private let texts = UIStackView()

    init() {
        super.init(frame: .zero)
        tile.isUserInteractionEnabled = false
        tile.pin(to: symbolButton)
        symbolButton.accessibilityLabel = AppStrings.localized("editor.task.symbolColor")
        symbolButton.accessibilityIdentifier = "task.detail.icon.edit"

        titleView.font = Theme.font(.title3, weight: .semibold)
        titleView.isSingleParagraph = true
        titleView.accessibilityLabel = AppStrings.localized("editor.task.name")
        titleView.accessibilityIdentifier = "task.editor.title.field"
        pathLabel.font = .preferredFont(forTextStyle: .subheadline)
        pathLabel.textColor = .secondaryLabel
        pathLabel.accessibilityIdentifier = "task.detail.identity"
        noteLabel.font = Theme.font(.caption1, monospacedDigits: true)
        noteLabel.textColor = .secondaryLabel
        noteLabel.accessibilityIdentifier = "task.detail.note"
        for label in [pathLabel, noteLabel] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        elapsedLabel.font = Theme.font(.title3, weight: .semibold, monospacedDigits: true)
        elapsedLabel.accessibilityIdentifier = "task.detail.elapsed"
        timerButton.accessibilityIdentifier = "task.detail.timer"

        for view in [titleView, pathLabel, noteLabel] { texts.addArrangedSubview(view) }
        texts.axis = .vertical
        texts.spacing = 3
        let identity = UIStackView(arrangedSubviews: [symbolButton, texts])
        identity.alignment = .center
        identity.spacing = 14
        for view in [identity, timerButton] { addArrangedSubview(view) }
        spacing = 12
        updateForTraits()
        registerForTraitChanges(
            [UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self]
        ) { (view: Self, _) in view.updateForTraits() }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ content: Content) {
        tile.configure(content.visual)
        symbolButton.onlyAction(for: .primaryActionTriggered, content.onSymbol)
        titleView.onChange = content.onTitleChange
        titleView.onEndEditing = content.onTitleEnd
        titleView.setTextIfNeeded(content.title)
        pathLabel.text = content.path
        noteLabel.attributedText = content.note?.attributedText
        noteLabel.hide(when: content.note == nil)
        if let start = content.runningSince {
            elapsedLabel.configure(startedAt: start, endedAt: nil)
        } else {
            elapsedLabel.stop()
        }
        elapsedLabel.hide(when: content.runningSince == nil)
        // It moves across the button while it goes.
        elapsedLabel.alpha = content.runningSince == nil ? 0 : 1
        timerButton.hide(when: content.timer == nil)
        if let timer = content.timer {
            timerButton.configure(kind: timer.kind, taskTitle: content.title, style: timer.style)
        }
        timerButton.onTap = content.onTimer
    }

    private func updateForTraits() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        axis = stacks ? .vertical : .horizontal
        alignment = stacks ? .leading : .center
        // Beside the title it would leave too little room for the words.
        let isNarrow = stacks || traitCollection.horizontalSizeClass == .compact
        elapsedLabel.setContentHuggingPriority(isNarrow ? .defaultLow : .required, for: .horizontal)
        if isNarrow { texts.addArrangedSubview(elapsedLabel) } else { insertArrangedSubview(elapsedLabel, at: 1) }
    }
}
