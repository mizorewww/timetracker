import SnapKit
import UIKit

/// A task outside of the text of a page, in line with the tasks in it: its circle, its name with
/// what is to be known below, and the buttons after them.
final class TaskLineRowView: UIView {
    struct Content: Hashable {
        let taskID: UUID
        let title: String
        let isCompleted: Bool
        let colorHex: String
        let detail: String
        var isLate = false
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
    private let insertButton = PressableButton(type: .system)
    private let timerButton = TaskTimerButton()
    private var completionCenterY: Constraint?
    private var shownID: UUID?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.adjustsFontForContentSizeCategory = true

        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.isLayoutMarginsRelativeArrangement = true
        textStack.insetsLayoutMarginsFromSafeArea = false
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(detailLabel)

        insertButton.configuration = .bare
        insertButton.configuration?.image = UIImage(systemName: "text.badge.plus")
        insertButton.configuration?.baseForegroundColor = .secondaryLabel
        insertButton.configuration?.preferredSymbolConfigurationForImage = .init(textStyle: .body)
        insertButton.maximumContentSizeCategory = IconView.maximumContentSizeCategory
        insertButton.snp.makeConstraints { $0.size.greaterThanOrEqualTo(Theme.minimumTarget) }

        completionButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.onToggle?() }
        insertButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.onInsert?() }
        timerButton.onTap = { [weak self] in self?.onTimer?() }

        insertButton.setContentHuggingPriority(.required, for: .horizontal)
        insertButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [textStack, insertButton, timerButton])
        row.alignment = .top
        addSubview(completionButton)
        addSubview(row)

        completionButton.snp.makeConstraints { make in
            make.leading.equalToSuperview()
            completionCenterY = make.centerY.equalTo(titleLabel.snp.top).constraint
            make.bottom.lessThanOrEqualToSuperview()
        }
        row.snp.makeConstraints { make in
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
            isCompleted: content.isCompleted,
            colorHex: content.colorHex,
            animated: isSame && window != nil
        )
        completionButton.accessibilityLabel = content.title

        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        titleLabel.attributedText = .strikethrough(content.title, completed: content.isCompleted, font: font)
        detailLabel.text = content.detail
        detailLabel.textColor = content.isLate ? .systemRed : .secondaryLabel
        detailLabel.hide(when: content.detail.isEmpty)
        insertButton.hide(when: content.isInsertable == false)
        insertButton.accessibilityLabel = String(format: AppStrings.localized("today.also.insertFormat"), content.title)
        timerButton.hide(when: content.timerKind == nil)
        if let kind = content.timerKind { timerButton.configure(kind: kind, taskTitle: content.title, style: .quiet) }
        updateForContentSize()
    }

    private func updateForContentSize() {
        let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleLabel.numberOfLines = isAX ? 0 : 2
        detailLabel.numberOfLines = isAX ? 0 : 1
        let lineH = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
        completionCenterY?.update(offset: floor(lineH / 2))
        completionButton.updateTraitsIfNeeded()
        let margin = max(4, floor((completionButton.intrinsicContentSize.height - lineH) / 2))
        textStack.directionalLayoutMargins = .init(top: margin, leading: 0, bottom: margin, trailing: 4)
    }
}
