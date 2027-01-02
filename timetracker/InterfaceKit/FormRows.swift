import SnapKit
import UIKit

/// Ready-made rows for forms and settings pages.
extension ListRow {
    /// A title with an optional value, subtitle and icon.
    static func text(
        id: String,
        title: String,
        value: String? = nil,
        subtitle: String? = nil,
        symbol: String? = nil,
        titleColor: UIColor = .label,
        showsDisclosure: Bool = false,
        onSelect: (() -> Void)? = nil
    ) -> ListRow {
        var row = ListRow(
            id: id,
            content: [title, value, subtitle, symbol, titleColor.description] as [String?],
            configuration: { state in
                var content = value == nil ? UIListContentConfiguration.subtitleCell() : .valueCell()
                content.text = title
                content.secondaryText = value ?? subtitle
                content.showIcon(symbol, for: state)
                content.textProperties.color = titleColor
                content.secondaryTextProperties.color = .secondaryLabel
                return content.updated(for: state)
            },
            onSelect: onSelect
        )
        if showsDisclosure { row.accessories = [.disclosureIndicator()] }
        return row
    }

    /// A small remark on the row above, by default a validation problem.
    static func message(
        id: String,
        text: String,
        symbol: String? = "exclamationmark.triangle.fill",
        color: UIColor = .systemRed
    ) -> ListRow {
        ListRow(
            id: id,
            content: [text, symbol, color] as [AnyHashable?],
            configuration: { state in
                var content = UIListContentConfiguration.cell()
                content.text = text
                content.textProperties.font = .preferredFont(forTextStyle: .footnote)
                content.textProperties.color = color
                content.image = symbol.flatMap { UIImage(systemName: $0) }
                content.imageProperties.tintColor = color
                content.imageProperties.preferredSymbolConfiguration = .init(textStyle: .footnote)
                return content.updated(for: state)
            }
        ).copyable(text)
    }

    /// A full-width action.
    static func button(
        id: String,
        title: String,
        symbol: String? = nil,
        isDestructive: Bool = false,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> ListRow {
        let color: UIColor = isEnabled ? (isDestructive ? .systemRed : .tintColor) : .tertiaryLabel
        return ListRow(
            id: id,
            content: [title, symbol, isDestructive.description, isEnabled.description] as [String?],
            configuration: { state in
                var content = UIListContentConfiguration.cell()
                content.text = title
                content.showIcon(symbol, tint: color, for: state)
                content.textProperties.color = color
                return content.updated(for: state)
            },
            onSelect: isEnabled ? action : nil
        )
    }

    /// "3 completed", which shows or hides those rows.
    static func completedToggle(
        id: String, count: Int, isExpanded: Bool, onSelect: @escaping () -> Void
    ) -> ListRow {
        let title = String.localizedStringWithFormat(AppStrings.localized("tasks.completed.countFormat"), count)
        var row = ListRow(
            id: id,
            content: [title, isExpanded.description],
            configuration: { state in
                var config = UIListContentConfiguration.cell()
                config.text = title
                config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
                config.textProperties.color = .secondaryLabel
                config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
                return config.updated(for: state)
            },
            isExpanded: isExpanded,
            background: { _ in .clear() },
            onSelect: onSelect
        )
        row.isReorderable = false
        row.accessibilityHint = AppStrings.localized(isExpanded ? "tasks.collapse" : "tasks.expand")
        return row
    }

    static func toggle(
        id: String,
        title: String,
        subtitle: String? = nil,
        isOn: Bool,
        isEnabled: Bool = true,
        onChange: @escaping (Bool) -> Void
    ) -> ListRow {
        control(id: id, title: title, subtitle: subtitle, make: { UISwitch() }) { (control: UISwitch) in
            if control.isOn != isOn { control.setOn(isOn, animated: control.window != nil) }
            control.isEnabled = isEnabled
            control.accessibilityLabel = title
            control.onlyAction(for: .valueChanged) { [weak control] in
                if let control { onChange(control.isOn) }
            }
        }
    }

    /// One choice out of a few, shown as a pop-up button.
    static func picker<Value: Equatable>(
        id: String,
        title: String,
        options: [(value: Value, title: String)],
        selection: Value,
        onChange: @escaping (Value) -> Void
    ) -> ListRow {
        control(id: id, title: title, make: {
            var configuration = UIButton.Configuration.bare
            configuration.contentInsets = .init(top: 6, leading: 0, bottom: 6, trailing: 0)
            // The title and the arrow do not follow the tint together.
            configuration.baseForegroundColor = .secondaryLabel
            let button = UIButton(configuration: configuration)
            button.showsMenuAsPrimaryAction = true
            button.changesSelectionAsPrimaryAction = true
            return button
        }, update: { (button: UIButton) in
            button.accessibilityLabel = title
            button.accessibilityValue = options.first { $0.value == selection }?.title
            button.menu = UIMenu(options: .singleSelection, children: options.map { option in
                UIAction(
                    title: option.title,
                    state: option.value == selection ? .on : .off
                ) { _ in onChange(option.value) }
            })
        })
    }

    static func date(
        id: String,
        title: String,
        date: Date,
        mode: UIDatePicker.Mode = .dateAndTime,
        range: (minimum: Date?, maximum: Date?) = (nil, nil),
        onChange: @escaping (Date) -> Void
    ) -> ListRow {
        control(id: id, title: title, make: { DateField(mode: mode) }, update: { field in
            field.configure(title: title, date: date, range: range) { onChange($0.keepingSeconds(of: date)) }
        })
    }

    static func stepper(
        id: String,
        title: String,
        subtitle: String? = nil,
        value: Int,
        range: ClosedRange<Int>,
        step: Int = 1,
        onChange: @escaping (Int) -> Void
    ) -> ListRow {
        control(id: id, title: title, subtitle: subtitle, make: { RowStepper() }, update: { stepper in
            stepper.minimumValue = Double(range.lowerBound)
            stepper.maximumValue = Double(range.upperBound)
            stepper.stepValue = Double(step)
            stepper.value = Double(value)
            stepper.accessibilityLabel = title
            stepper.accessibilityValue = "\(value)"
            stepper.onlyAction(for: .valueChanged) { [weak stepper] in
                if let stepper { onChange(Int(stepper.value)) }
            }
        })
    }

    /// With a title the field takes the rest of the row, otherwise all of it.
    static func textField(
        id: String,
        title: String? = nil,
        text: String,
        placeholder: String,
        returnKey: UIReturnKeyType = .done,
        configure: @escaping (FormTextField) -> Void = { _ in },
        onChange: @escaping (String) -> Void,
        onReturn: (() -> Void)? = nil,
        onEndEditing: (() -> Void)? = nil
    ) -> ListRow {
        let update: (FormTextField) -> Void = { field in
            field.returnKeyType = returnKey
            field.accessibilityLabel = title ?? placeholder
            field.onChange = onChange
            field.onReturn = onReturn
            field.onEndEditing = onEndEditing
            field.placeholder = placeholder
            // The field may come from another row. One being edited never does.
            if field.isEditing == false { field.resetInputTraits() }
            configure(field)
            if field.keyboardType != .numberPad { field.inputAccessoryView = nil }
            field.setTextIfNeeded(text)
        }
        guard let title else {
            return ListRow(id: id, configuration: { _ in
                ViewConfiguration<FormTextField>(
                    insets: .init(top: 0, leading: 16, bottom: 0, trailing: 16),
                    update: update
                )
            })
        }
        return control(id: id, title: title, fillsRow: true, make: { FormTextField() }, update: update)
    }

    /// A positive whole number. An empty field reports 0.
    static func numberField(
        id: String,
        title: String,
        value: Int,
        placeholder: String = "0",
        maximumDigits: Int = 9,
        onChange: @escaping (Int) -> Void,
        onEndEditing: (() -> Void)? = nil
    ) -> ListRow {
        textField(
            id: id,
            title: title,
            text: value == 0 ? "" : "\(value)",
            placeholder: placeholder,
            configure: { field in
                field.keyboardType = .numberPad
                field.maximumDigits = maximumDigits
                field.textAlignment = .right
                field.clearButtonMode = .never
                if field.inputAccessoryView == nil { field.inputAccessoryView = doneBar(for: field) }
            },
            onChange: { text in
                onChange(text.compactMap(\.wholeNumberValue).reduce(0) { $0 * 10 + $1 })
            },
            onEndEditing: onEndEditing
        )
    }

    /// The number pad has no key that closes it.
    static func doneBar(for field: UITextField) -> UIView {
        let bar = UIToolbar()
        // The system's Done is a blue check mark and looks like the one that saves.
        bar.items = [.flexibleSpace(), UIBarButtonItem(primaryAction: UIAction(
            title: AppStrings.done, image: UIImage(systemName: "keyboard.chevron.compact.down")
        ) { [weak field] _ in
            field?.resignFirstResponder()
        })]
        bar.sizeToFit()
        return bar
    }

    /// A few choices side by side.
    static func segments<Value: Equatable>(
        id: String,
        title: String,
        options: [(value: Value, title: String)],
        selection: Value,
        onChange: @escaping (Value) -> Void
    ) -> ListRow {
        ListRow(id: id, configuration: { _ in
            ViewConfiguration<SegmentedControl>(minimumHeight: Theme.minimumTarget, make: {
                SegmentedControl(items: options.map(\.title))
            }, update: { control in
                control.accessibilityLabel = title
                control.selectedSegmentIndex = options.firstIndex { $0.value == selection } ?? 0
                control.onlyAction(for: .valueChanged) { [weak control] in
                    guard let control else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    onChange(options[control.selectedSegmentIndex].value)
                }
            })
        })
    }

    static func textView(
        id: String,
        text: String,
        minimumHeight: CGFloat = 120,
        isEnabled: Bool = true,
        accessibilityLabel: String? = nil,
        onChange: @escaping (String) -> Void,
        onEndEditing: (() -> Void)? = nil
    ) -> ListRow {
        ListRow(id: id, configuration: { _ in
            ViewConfiguration<FormTextView>(minimumHeight: minimumHeight) { view in
                if view.isEditable != isEnabled { view.isEditable = isEnabled }
                view.accessibilityLabel = accessibilityLabel
                view.onChange = onChange
                view.onEndEditing = onEndEditing
                view.setTextIfNeeded(text)
            }
        })
    }

    /// A title on the leading edge and any control on the trailing one; the
    /// control wraps below the title when they do not fit.
    static func control<Control: UIView>(
        id: String,
        title: String,
        subtitle: String? = nil,
        fillsRow: Bool = false,
        make: @escaping () -> Control,
        update: @escaping (Control) -> Void
    ) -> ListRow {
        ListRow(id: id, configuration: { _ in
            ViewConfiguration<TitledControlView<Control>>(
                insets: fillsRow
                    ? .init(top: 0, leading: 16, bottom: 0, trailing: 16)
                    : .init(top: 6, leading: 16, bottom: 6, trailing: 16),
                minimumHeight: Theme.minimumTarget,
                make: { TitledControlView(control: make(), fillsRow: fillsRow) },
                update: { view in
                    view.titleLabel.text = title
                    if view.subtitleLabel.text != subtitle {
                        Motion.crossfade(view.subtitleLabel) { view.subtitleLabel.text = subtitle }
                    }
                    view.subtitleLabel.hide(when: subtitle == nil)
                    update(view.control)
                }
            )
        })
    }
}

extension UIControl {
    /// Replaces every action this control had for `event`.
    func onlyAction(for event: UIControl.Event, _ handler: @escaping () -> Void) {
        let identifier = UIAction.Identifier("form.only.\(event.rawValue)")
        removeAction(identifiedBy: identifier, for: event)
        addAction(UIAction(identifier: identifier) { _ in handler() }, for: event)
    }
}

extension UIView {
    /// Has the list measure the enclosing cell again.
    func invalidateCellSize() {
        var ancestor = superview
        while let view = ancestor, view is UICollectionViewCell == false { ancestor = view.superview }
        ancestor?.invalidateIntrinsicContentSize()
    }
}

final class TitledControlView<Control: UIView>: UIStackView {
    let titleLabel = UILabel()
    let subtitleLabel = UILabel()
    let control: Control
    private let fillsRow: Bool

    init(control: Control, fillsRow: Bool = false) {
        self.control = control
        self.fillsRow = fillsRow
        super.init(frame: .zero)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.textColor = .secondaryLabel
        for label in [titleLabel, subtitleLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        if fillsRow {
            titleLabel.setContentHuggingPriority(.required, for: .horizontal)
            titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        labels.axis = .vertical
        labels.spacing = 2
        addArrangedSubview(labels)
        addArrangedSubview(control)
        control.setContentHuggingPriority(fillsRow ? .fittingSizeLevel : .required, for: .horizontal)
        // The title of a pop-up button wraps, other controls have one width.
        control.setContentCompressionResistancePriority(
            fillsRow || control is UIButton ? .defaultLow : .required, for: .horizontal
        )
        spacing = 12
        updateAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.updateAxis() }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Also where it is no row of a list. In a sheet it takes the margins beside it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        rowTarget(at: point, hit: super.hitTest(point, with: event))
    }

    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        bounds.insetBy(dx: -16, dy: 0).contains(point)
    }

    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        // Beside a field a wrapping label would give up all its width.
        if fillsRow { titleLabel.numberOfLines = stacks ? 0 : 1 }
        axis = stacks ? .vertical : .horizontal
        alignment = stacks ? (fillsRow ? .fill : .leading) : .center
    }
}

/// Tells a text the model sets from an echo of the user's typing. A row can be
/// configured with a text that is a few keystrokes old; writing it back would
/// undo the newer ones and move the caret.
struct TypingEcho {
    private var known: [String] = []

    mutating func typed(_ text: String) {
        known.append(text)
    }

    /// Whether the model asks for a text the field has not shown lately.
    mutating func isNew(_ text: String) -> Bool {
        guard let index = known.lastIndex(of: text) else {
            known = [text]
            return true
        }
        known.removeFirst(index)
        return false
    }
}

extension UITextInput where Self: UIView {
    /// Scrolls the enclosing list until the row of the caret is clear of the keyboard and the bars above it.
    func revealCaret() {
        var ancestor = superview
        while let view = ancestor, view is UICollectionView == false { ancestor = view.superview }
        guard let list = ancestor as? UICollectionView, let caret = selectedTextRange?.end else { return }
        list.layoutIfNeeded()
        list.scrollRectToVisible(convert(caretRect(for: caret).insetBy(dx: 0, dy: -24), to: list), animated: false)
    }
}

final class FormTextField: UITextField, UITextFieldDelegate {
    private var echo = TypingEcho()
    var onChange: ((String) -> Void)?
    var onReturn: (() -> Void)?
    var onEndEditing: (() -> Void)?
    /// What a number field takes, whatever is typed or pasted.
    var maximumDigits = 9
    /// Without a name there is nothing to save: deleted altogether, it is again what it was.
    var isName = false
    private var textBefore = ""
    /// Its text is replaced more often than extended, as a number is, or a name that was only suggested.
    var isChosenWhole = false
    private var isReplacedWhole: Bool { isChosenWhole || keyboardType == .numberPad }
    /// Gives such a field the focus. The system's own tap would then place the caret and undo the selection.
    private lazy var numberTap = UITapGestureRecognizer(target: self, action: #selector(becomeFirstResponder))

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        clearButtonMode = .whileEditing
        delegate = self
        onlyAction(for: .editingChanged) { [weak self] in
            guard let self else { return }
            echo.typed(text ?? "")
            onChange?(text ?? "")
        }
        addGestureRecognizer(numberTap)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        let isIdleNumber = isReplacedWhole && isEditing == false
        if gesture === numberTap { return isIdleNumber }
        // Holding the finger down still places the caret.
        if isIdleNumber, gesture.view === self, gesture is UILongPressGestureRecognizer == false { return false }
        return super.gestureRecognizerShouldBegin(gesture)
    }

    /// What the row asked for while the user was typing.
    private var waitingText: String?

    /// A field being edited keeps its own text until the editing ends. Setting
    /// it makes UIKit handle the keys still waiting, here amid a list update.
    func setTextIfNeeded(_ value: String) {
        guard isEditing == false else { return waitingText = value }
        guard echo.isNew(value), text != value else { return }
        text = value
    }

    func resetInputTraits() {
        keyboardType = .default
        isChosenWhole = false
        isName = false
        textAlignment = .natural
        clearButtonMode = .whileEditing
        autocapitalizationType = .sentences
        autocorrectionType = .default
    }

    func textField(_: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        guard keyboardType == .numberPad else { return true }
        let room = max(0, maximumDigits - (text ?? "").utf16.count + range.length)
        let digits = String(string.filter { $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }.prefix(room))
        guard digits != string else { return true }
        if digits.isEmpty == false { insertText(digits) }
        return false
    }

    /// Behind text that ends at the right edge the caret would lie outside the
    /// field, which cuts it off.
    override func caretRect(for position: UITextPosition) -> CGRect {
        var caret = super.caretRect(for: position)
        if caret.maxX > editingRect(forBounds: bounds).maxX { caret.origin.x -= caret.width }
        return caret
    }

    /// The whole row takes the tap.
    override var intrinsicContentSize: CGSize {
        var size = super.intrinsicContentSize
        size.height = max(size.height + 12, Theme.minimumTarget)
        return size
    }

    func textFieldShouldReturn(_: UITextField) -> Bool {
        // Never intercept Return while an input method is composing candidates.
        guard markedTextRange == nil else { return true }
        if let onReturn { onReturn() } else { resignFirstResponder() }
        return false
    }

    func textFieldDidBeginEditing(_: UITextField) {
        textBefore = text ?? ""
        if isReplacedWhole { selectAll(nil) }
    }

    func textFieldDidEndEditing(_: UITextField) {
        if let waitingText {
            self.waitingText = nil
            setTextIfNeeded(waitingText)
        }
        if isName, UserText.singleLine(text ?? "").isEmpty, UserText.singleLine(textBefore).isEmpty == false {
            text = textBefore
            echo.typed(textBefore)
            onChange?(textBefore)
            next?.undoManager?.showNotRenamed(textBefore)
        }
        onEndEditing?()
    }
}

final class SegmentedControl: UISegmentedControl {
    /// UIKit takes the ring of the keyboard focus away when such a control
    /// appears. The row that has the focus draws it again with its next layout.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        (UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView)?.setNeedsLayout()
    }
}

final class FormTextView: GrowingTextView {
    private var echo = TypingEcho()
    /// Return ends editing, or runs `onReturn`, instead of starting a new line.
    /// Tab ends it too.
    override var isSingleParagraph: Bool {
        didSet { returnKeyType = isSingleParagraph ? .done : .default }
    }

    /// Shown while it is empty.
    var placeholder: String? {
        didSet {
            accessibilityLabel = placeholder
            hint.text = placeholder
            addSubview(hint)
            hint.snp.makeConstraints {
                $0.top.equalTo(frameLayoutGuide).inset(textContainerInset.top)
                $0.horizontalEdges.equalTo(frameLayoutGuide)
            }
        }
    }

    private let hint = {
        let hint = UILabel()
        hint.font = .preferredFont(forTextStyle: .body)
        hint.adjustsFontForContentSizeCategory = true
        hint.textColor = .placeholderText
        hint.numberOfLines = 0
        return hint
    }()

    override var text: String! {
        didSet { hint.isHidden = text.isEmpty == false }
    }

    var onReturn: (() -> Void)?
    var onDeleteEmpty: (() -> Void)?
    /// Saves what was typed before a step of the window is recorded. Without it the editing ends.
    var onEndTyping: (() -> Void)?
    var onAccessibilityActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        if isUserInteractionEnabled == false, let onAccessibilityActivate {
            onAccessibilityActivate()
            return true
        }
        return super.accessibilityActivate()
    }

    /// Shift+Tab does not arrive as text. An input method keeps it while it
    /// composes.
    override var keyCommands: [UIKeyCommand]? {
        guard isSingleParagraph, markedTextRange == nil else { return super.keyCommands }
        let back = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(resignFirstResponder))
        back.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [back]
    }

    override func deleteBackward() {
        if text.isEmpty, let onDeleteEmpty { onDeleteEmpty() } else { super.deleteBackward() }
    }

    /// A view being edited keeps its own text, as in `FormTextField`.
    func setTextIfNeeded(_ value: String) {
        guard isFirstResponder == false, echo.isNew(value), text != value else { return }
        text = value
    }

    /// Shows `value` whatever was typed before.
    func replaceText(_ value: String, isStruckThrough: Bool) {
        echo = TypingEcho()
        attributedText = .strikethrough(
            value,
            completed: isStruckThrough,
            font: .preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        )
    }

    func textView(_: UITextView, shouldChangeTextIn range: NSRange, replacementText: String) -> Bool {
        // Let an active input method commit candidates instead of ending editing.
        guard markedTextRange == nil, isSingleParagraph, replacementText.contains(where: { $0.isNewline || $0 == "\t" }) else { return true }
        if replacementText == "\t" {
            resignFirstResponder()
        } else if replacementText == "\n" {
            if let onReturn { onReturn() } else { resignFirstResponder() }
        } else {
            insertOnOneLine(replacementText, in: range)
        }
        return false
    }

    override func textViewDidChange(_ view: UITextView) {
        echo.typed(text)
        hint.isHidden = text.isEmpty == false
        onChange?(text)
        super.textViewDidChange(view)
    }
}

private extension Date {
    /// A time that was chosen is a whole minute. One that stayed, with only the day changed, keeps its seconds.
    func keepingSeconds(of old: Date) -> Date {
        let calendar = Calendar.current
        let time = calendar.dateComponents([.hour, .minute], from: self)
        guard let start = calendar.dateInterval(of: .minute, for: self)?.start,
              let oldStart = calendar.dateInterval(of: .minute, for: old)?.start
        else { return self }
        return time == calendar.dateComponents([.hour, .minute], from: old) ? start.addingTimeInterval(old.timeIntervalSince(oldStart)) : start
    }
}
