import SnapKit
import UIKit

/// The circle that marks a checklist or Inbox item done.
final class CompletionButton: PressableButton {
    init() {
        super.init(frame: .zero)
        configuration = .bare
        configuration?.contentInsets = .init(top: 0, leading: 0, bottom: 0, trailing: Self.spacing)
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.invalidateIntrinsicContentSize()
        }
        accessibilityLabel = AppStrings.localized("editor.checklist.completionControl")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Between an icon and its title in other rows.
    private static let spacing: CGFloat = 12

    /// The circle and the title are where other rows have their icon and title.
    override var intrinsicContentSize: CGSize {
        let side = max(IconView.side(compatibleWith: traitCollection) + Self.spacing, Theme.minimumTarget)
        return CGSize(width: side, height: side)
    }

    /// `animated` is for the user's own change; a reused row just shows its state.
    func configure(isCompleted: Bool, colorHex: String, animated: Bool) {
        let state = isCompleted ? "completed" : "incomplete"
        accessibilityValue = AppStrings.localized("editor.checklist.state.\(state)")
        accessibilityHint = AppStrings.localized(
            isCompleted ? "editor.checklist.action.markIncomplete" : "editor.checklist.action.markComplete"
        )
        configuration?.image = UIImage(
            systemName: isCompleted ? "checkmark.circle.fill" : "circle",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .title3)
        )
        configuration?.symbolContentTransition = animated ? Motion.symbolReplacement : nil
        configuration?.baseForegroundColor = isCompleted
            ? UIColor.task(hex: ChecklistVisualSanitizer.sanitizedColor(colorHex)) ?? .tintColor
            : .tertiaryLabel
    }
}

/// A checkable item whose title is edited in place: tapping the row starts
/// editing, Return or leaving the field commits.
final class ChecklistRowView: UIStackView {
    struct Content {
        let id: UUID
        let title: String
        var subtitle: String?
        let isCompleted: Bool
        var colorHex = ChecklistVisualSanitizer.defaultColor
        let placeholder: String
        /// For UI tests: "<prefix>.<id>" is the title, "<prefix>.completion.<id>" the circle.
        var identifierPrefix: String?
        /// Receives the trimmed, changed, non-empty title.
        let onRename: (String) -> Void
        let onToggle: () -> Void
        /// Receives the text after every keystroke.
        var onType: ((String) -> Void)?
        /// Runs on Return instead of ending the editing.
        var onReturn: (() -> Void)?
        /// Runs on Delete in an empty field.
        var onDeleteEmpty: (() -> Void)?
        var onEndEditing: (() -> Void)?
    }

    private let completionButton = CompletionButton()
    private let titleView = FormTextView()
    private let subtitleLabel = UILabel()
    private let texts = UIStackView()
    /// Extra controls after the title.
    let trailing = UIStackView()
    private var content: Content?
    /// What the field showed before anything was typed.
    private var shownTitle: String?

    init() {
        super.init(frame: .zero)
        alignment = .top
        titleView.isSingleParagraph = true
        // A tap reaches the row, so a long press can still drag it.
        titleView.isUserInteractionEnabled = false
        titleView.textContainerInset = .init(top: 11, left: 0, bottom: 11, right: 0)
        subtitleLabel.font = Theme.font(.caption1, monospacedDigits: true)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.numberOfLines = 0
        subtitleLabel.isHidden = true
        texts.axis = .vertical
        texts.spacing = 2
        texts.isLayoutMarginsRelativeArrangement = true
        texts.directionalLayoutMargins = .zero
        for view in [titleView, subtitleLabel] { texts.addArrangedSubview(view) }
        for view in [completionButton, texts, trailing] { addArrangedSubview(view) }
        titleView.onChange = { [weak self] in self?.content?.onType?($0) }
        titleView.onEndEditing = { [weak self] in self?.commit() }
        completionButton.onlyAction(for: .primaryActionTriggered) { [weak self] in
            // Saves a title still being typed first.
            self?.titleView.resignFirstResponder()
            self?.content?.onToggle()
        }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ content: Content) {
        let isSameItem = self.content?.id == content.id
        let changesState = isSameItem && self.content?.isCompleted != content.isCompleted
        self.content = content
        completionButton.configure(
            isCompleted: content.isCompleted, colorHex: content.colorHex, animated: isSameItem && window != nil
        )
        completionButton.accessibilityIdentifier = content.identifierPrefix.map { "\($0).completion.\(content.id)" }
        titleView.accessibilityIdentifier = content.identifierPrefix.map { "\($0).\(content.id)" }
        titleView.accessibilityLabel = content.placeholder
        titleView.onReturn = content.onReturn
        titleView.onDeleteEmpty = content.onDeleteEmpty
        titleView.returnKeyType = content.onReturn == nil ? .done : .next
        let hasSubtitle = content.subtitle?.isEmpty == false
        subtitleLabel.text = content.subtitle
        subtitleLabel.hide(when: hasSubtitle == false)
        titleView.textContainerInset = .init(top: 11, left: 0, bottom: hasSubtitle ? 2 : 11, right: 0)
        texts.directionalLayoutMargins = .init(top: 0, leading: 0, bottom: hasSubtitle ? 9 : 0, trailing: 0)
        guard titleView.isFirstResponder == false else {
            // A row that hears of every keystroke is given back what was typed.
            // Another title was made elsewhere and only goes on from here.
            if content.onType != nil { titleView.setTextIfNeeded(content.title) }
            return
        }
        if changesState { Motion.crossfade(titleView, showTitle) } else { showTitle() }
    }

    func beginEditing() {
        titleView.isUserInteractionEnabled = true
        titleView.becomeFirstResponder()
    }

    /// Saves a title still being typed without ending the editing.
    func saveTypedTitle() {
        guard titleView.isFirstResponder, let content, let title = typedTitle else { return }
        shownTitle = title
        content.onRename(title)
    }

    /// The trimmed title, unless it is empty, unchanged or was never edited.
    private var typedTitle: String? {
        let title = titleView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || title == content?.title || title == shownTitle ? nil : title
    }

    private func showTitle() {
        guard let content else { return }
        shownTitle = content.title
        titleView.replaceText(content.title, isStruckThrough: content.isCompleted)
    }

    private func commit() {
        titleView.isUserInteractionEnabled = false
        guard let content else { return }
        if let title = typedTitle { content.onRename(title) } else { showTitle() }
        content.onEndEditing?()
    }
}
