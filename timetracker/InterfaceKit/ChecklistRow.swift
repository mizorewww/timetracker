import SnapKit
import UIKit

/// The circle that marks a checklist or Inbox item done.
final class CompletionButton: PressableButton {
    /// How far the hit target reaches into the margin of the row. The button starts that much before the
    /// margin, so that the circle stands where rows without one begin.
    static let leadingInset: CGFloat = 16
    /// Between an icon and its title in other rows.
    private static let trailingInset: CGFloat = 12
    /// Matches `ChecklistRowView`'s vertical text inset so the circle aligns with line 1.
    private static let titleTopInset: CGFloat = 13

    /// The first line of the title, which grows on where the circle stops.
    var titleLineHeight: CGFloat? {
        didSet { updateMetrics() }
    }

    /// `.center` is the place of an `IconView`, `.leading` that of a text.
    init(alignment: UIControl.ContentHorizontalAlignment = .center) {
        super.init(frame: .zero)
        configuration = .bare
        contentHorizontalAlignment = alignment
        contentVerticalAlignment = .top
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.updateMetrics()
        }
        accessibilityLabel = AppStrings.localized("editor.checklist.completionControl")
        updateMetrics()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The circle and the title line up with `IconView` rows, while the hit area
    /// spans from the margin of the row to the start of the title (>= 44pt).
    override var intrinsicContentSize: CGSize {
        let iconSide = IconView.side(compatibleWith: traitCollection)
        let width = max(Self.leadingInset + iconSide + Self.trailingInset, Theme.minimumTarget)
        let height = max(iconSide + 16, Theme.minimumTarget)
        return CGSize(width: width, height: height)
    }

    private func updateMetrics() {
        let bodyLineHeight = titleLineHeight
            ?? UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
        let symbolTraits = traitCollection.preferredContentSizeCategory > IconView.maximumContentSizeCategory
            ? UITraitCollection(preferredContentSizeCategory: IconView.maximumContentSizeCategory)
            : traitCollection
        let symbolFont = UIFont.preferredFont(forTextStyle: .title3, compatibleWith: symbolTraits)
        let symbolHeight = UIImage(
            systemName: "circle",
            withConfiguration: UIImage.SymbolConfiguration(font: symbolFont)
        )?.size.height ?? 24
        let topInset = max(4, (Self.titleTopInset + bodyLineHeight / 2 - symbolHeight / 2).rounded())
        configuration?.contentInsets = .init(
            top: topInset,
            leading: Self.leadingInset,
            bottom: 4,
            trailing: Self.trailingInset
        )
        invalidateIntrinsicContentSize()
    }

    /// `animated` is for the user's own change; a reused row just shows its state.
    /// The items of a checklist are square, so that they are no tasks at a glance.
    /// A task has its color before it is done as well. One that cannot be ticked is dashed. It still answers why.
    func configure(
        isCompleted: Bool, isAvailable: Bool = true, colorHex: String, isSquare: Bool = false, isTask: Bool = true, animated: Bool
    ) {
        let state = isCompleted ? "completed" : "incomplete"
        accessibilityValue = AppStrings.localized("editor.checklist.state.\(state)")
        accessibilityHint = isAvailable == false ? nil : AppStrings.localized(
            isCompleted ? "editor.checklist.action.markIncomplete" : "editor.checklist.action.markComplete"
        )
        configuration?.image = UIImage(
            systemName: (isSquare ? ["checkmark.square.fill", "square"] : ["checkmark.circle.fill", isAvailable ? "circle" : "circle.dashed"])[isCompleted ? 0 : 1],
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .title3)
        )
        configuration?.symbolContentTransition = animated ? Motion.symbolReplacement : nil
        configuration?.baseForegroundColor = isCompleted || isTask && isAvailable
            ? UIColor.task(hex: ChecklistVisualSanitizer.sanitizedColor(colorHex)) ?? .tintColor
            : .secondaryLabel
    }
}

/// A checkable item whose title is edited in place: tapping anywhere in the
/// title area starts editing, Return or leaving the field commits. The
/// completion button and title area are strictly non-overlapping, and horizontal
/// swipes cancel the tap recognizer instead of opening the keyboard.
final class ChecklistRowView: UIStackView, UIGestureRecognizerDelegate {
    struct Content {
        let id: UUID
        let title: String
        var subtitle: String?
        let isCompleted: Bool
        var colorHex = ChecklistVisualSanitizer.defaultColor
        var isSquare = false
        let placeholder: String
        /// For UI tests: "<prefix>.<id>" is the title, "<prefix>.completion.<id>" the circle.
        var identifierPrefix: String?
        /// Whether the controls after the title stay when it is not being edited.
        var showsTrailingWhenIdle = false
        /// Receives the trimmed, changed, non-empty title, also before the editing ends.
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
    private let titleContainer = UIView()
    private let titleView = FormTextView()
    private lazy var titleTap = UITapGestureRecognizer(target: self, action: #selector(handleTitleTap))
    private var titleTrailingConstraint: Constraint?
    private let subtitleLabel = UILabel()
    private let texts = UIStackView()
    /// Extra controls after the title. A title being edited always has them.
    let trailing = UIStackView()
    private var content: Content?
    /// The title before the editing, which it gets back when it is deleted altogether.
    private var titleBefore = ""
    private var isPartSaved = false

    init() {
        super.init(frame: .zero)
        alignment = .fill
        titleView.isSingleParagraph = true
        // Kept non-interactive until tapped so swipes, context menus and drags
        // pass straight to the collection view.
        titleView.isUserInteractionEnabled = false
        titleView.textContainerInset = .init(top: 13, left: 0, bottom: 13, right: 0)
        subtitleLabel.font = Theme.font(.caption1, monospacedDigits: true)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.numberOfLines = 0
        texts.axis = .vertical
        texts.spacing = 2
        texts.isLayoutMarginsRelativeArrangement = true
        for view in [titleView, subtitleLabel] { texts.addArrangedSubview(view) }
        titleContainer.addSubview(texts)
        texts.snp.makeConstraints { make in
            make.top.leading.bottom.equalToSuperview()
            titleTrailingConstraint = make.trailing.equalToSuperview().inset(16).constraint
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        titleTap.delegate = self
        addGestureRecognizer(titleTap)
        trailing.alignment = .top
        for view in [completionButton, titleContainer, trailing] { addArrangedSubview(view) }
        titleView.onChange = { [weak self] in
            // What an input method still composes is no title yet.
            if self?.titleView.markedTextRange == nil { self?.content?.onType?($0) }
            self?.updateTrailing(isEditing: true)
        }
        titleView.onEndEditing = { [weak self] in self?.commit() }
        titleView.onAccessibilityActivate = { [weak self] in self?.beginEditing() }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.updateTitleLineHeight()
        }
        updateTitleLineHeight()
        // The list only gets its place above the keyboard after the caret is in the title.
        NotificationCenter.default.addObserver(self, selector: #selector(revealTitle), name: UIResponder.keyboardDidShowNotification, object: nil)
        completionButton.onlyAction(for: .primaryActionTriggered) { [weak self] in
            guard let self else { return }
            // Saves a title still being typed first. An item of a checklist stays where it is, and
            // the keyboard with it: the list would move under the finger.
            if content?.isSquare != true || isEmptied { titleView.resignFirstResponder() }
            content?.onToggle()
        }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateTitleLineHeight() {
        completionButton.titleLineHeight = UIFont
            .preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
    }

    /// While rows are selected, only those that can be have a circle.
    func configure(_ content: Content, isSelecting: Bool = false) {
        completionButton.alpha = isSelecting ? 0 : 1
        let isSameItem = self.content?.id == content.id
        let changesState = isSameItem && self.content?.isCompleted != content.isCompleted
        self.content = content
        updateTrailing(isEditing: titleView.isFirstResponder)
        completionButton.configure(
            isCompleted: content.isCompleted, colorHex: content.colorHex, isSquare: content.isSquare, isTask: false,
            animated: isSameItem && window != nil
        )
        completionButton.accessibilityIdentifier = content.identifierPrefix.map { "\($0).completion.\(content.id)" }
        if content.title.isEmpty == false { completionButton.accessibilityLabel = content.title }
        titleView.accessibilityIdentifier = content.identifierPrefix.map { "\($0).\(content.id)" }
        titleView.accessibilityLabel = content.placeholder
        titleView.accessibilityHint = AppStrings.localized("inbox.editTitleHint")
        titleView.onReturn = content.onReturn
        titleView.onEndTyping = content.isSquare ? { [weak self] in self?.endTyping() } : nil
        titleView.onDeleteEmpty = content.onDeleteEmpty
        titleView.returnKeyType = content.onReturn == nil ? .done : .next
        let hasSubtitle = content.subtitle?.isEmpty == false
        subtitleLabel.text = content.subtitle
        subtitleLabel.hide(when: hasSubtitle == false)
        titleView.textContainerInset = .init(top: 13, left: 0, bottom: hasSubtitle ? 2 : 13, right: 0)
        texts.directionalLayoutMargins = .init(top: 0, leading: 0, bottom: hasSubtitle ? 9 : 0, trailing: 0)
        guard titleView.isFirstResponder == false else { return }
        if changesState { Motion.crossfade(titleView, showTitle) } else { showTitle() }
    }

    @objc private func revealTitle() {
        if titleView.isFirstResponder { titleView.revealCaret() }
    }

    func beginEditing() {
        beginEditing(at: nil)
    }

    func beginEditing(at point: CGPoint?) {
        titleView.isUserInteractionEnabled = true
        if titleView.isFirstResponder == false {
            titleBefore = content?.title ?? ""
            isPartSaved = false
        }
        titleView.becomeFirstResponder()
        updateTrailing(isEditing: true)
        if let point, let position = titleView.closestPosition(to: point) {
            titleView.selectedTextRange = titleView.textRange(from: position, to: position)
        }
        titleView.revealCaret()
    }

    /// An item without a title goes away with the editing, so it gets no controls yet.
    private func updateTrailing(isEditing: Bool) {
        let isTitled = titleView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let shows = trailing.arrangedSubviews.isEmpty == false
            && (content?.showsTrailingWhenIdle == true || isEditing && isTitled)
        trailing.hide(when: shows == false)
        titleTrailingConstraint?.update(inset: shows ? 4 : 16)
    }

    /// Saves a title still being typed without ending the editing.
    func saveTypedTitle() {
        guard titleView.isFirstResponder, let content, let title = typedTitle else { return }
        isPartSaved = true
        content.onRename(title)
    }

    /// All of the row after the title is the title's.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: CGPoint(x: min(point.x, bounds.maxX - 1), y: point.y), with: event)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === titleTap {
            return titleView.isFirstResponder == false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    @objc private func handleTitleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        beginEditing(at: gesture.location(in: titleView))
    }

    private var isEmptied: Bool { UserText.singleLine(titleView.text).isEmpty }

    /// The trimmed title, unless it is unchanged or was never edited.
    private var typedTitle: String? {
        let title = isEmptied ? titleBefore : titleView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return title == content?.title || title == titleBefore && isPartSaved == false ? nil : title
    }

    private func showTitle() {
        guard let content else { return }
        titleView.replaceText(content.title, isStruckThrough: content.isCompleted)
    }

    private func commit() {
        titleView.isUserInteractionEnabled = false
        updateTrailing(isEditing: false)
        guard content != nil else { return }
        if isEmptied, titleBefore.isEmpty == false { undoManager?.showNotRenamed(titleBefore) }
        if typedTitle == nil { showTitle() }
        saveTitle()
    }

    /// What was typed so far is a step of its own, and the editing goes on. While an input method composes,
    /// it becomes one later, and the candidates stay.
    private func endTyping() {
        guard titleView.markedTextRange == nil else { return }
        guard isEmptied == false else { return _ = titleView.resignFirstResponder() }
        titleView.undoManager?.removeAllActions()
        saveTitle()
        titleBefore = titleView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        isPartSaved = false
    }

    private func saveTitle() {
        if let title = typedTitle { content?.onRename(title) }
        content?.onEndEditing?()
    }
}
