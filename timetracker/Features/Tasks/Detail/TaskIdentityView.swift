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
        let titleError: String?
        let path: String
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
    private let errorLabel = UILabel()
    private let timerButton = TaskTimerButton()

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
        errorLabel.font = .preferredFont(forTextStyle: .footnote)
        errorLabel.textColor = .systemRed
        errorLabel.accessibilityIdentifier = "task.editor.title.error"
        for label in [pathLabel, errorLabel] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        timerButton.accessibilityIdentifier = "task.detail.timer"

        let texts = UIStackView(arrangedSubviews: [titleView, pathLabel, errorLabel])
        texts.axis = .vertical
        texts.spacing = 3
        let identity = UIStackView(arrangedSubviews: [symbolButton, texts])
        identity.alignment = .center
        identity.spacing = 14
        for view in [identity, timerButton] { addArrangedSubview(view) }
        spacing = 12
        updateAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.updateAxis() }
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
        errorLabel.text = content.titleError
        errorLabel.isHidden = content.titleError == nil
        timerButton.isHidden = content.timer == nil
        if let timer = content.timer {
            timerButton.configure(kind: timer.kind, taskTitle: content.title, style: timer.style)
        }
        timerButton.onTap = content.onTimer
    }

    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        axis = stacks ? .vertical : .horizontal
        alignment = stacks ? .leading : .center
    }
}
