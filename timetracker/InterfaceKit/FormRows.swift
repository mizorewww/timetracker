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
        identifier: String? = nil,
        onSelect: (() -> Void)? = nil
    ) -> ListRow {
        var row = ListRow(
            id: id,
            content: [title, value, subtitle, symbol, titleColor.description] as [String?],
            configuration: { state in
                var content = value == nil ? UIListContentConfiguration.subtitleCell() : .valueCell()
                content.text = title
                content.secondaryText = value ?? subtitle
                content.image = symbol.flatMap { UIImage(systemName: $0) }
                content.textProperties.color = titleColor
                content.secondaryTextProperties.color = .secondaryLabel
                return content.updated(for: state)
            },
            identifier: identifier,
            onSelect: onSelect
        )
        if showsDisclosure { row.accessories = [.disclosureIndicator()] }
        return row
    }

    /// A full-width action.
    static func button(
        id: String,
        title: String,
        symbol: String? = nil,
        isDestructive: Bool = false,
        isEnabled: Bool = true,
        identifier: String? = nil,
        action: @escaping () -> Void
    ) -> ListRow {
        let color: UIColor = isEnabled ? (isDestructive ? .systemRed : .tintColor) : .tertiaryLabel
        return ListRow(
            id: id,
            content: [title, symbol, isDestructive.description, isEnabled.description] as [String?],
            configuration: { state in
                var content = UIListContentConfiguration.cell()
                content.text = title
                content.image = symbol.flatMap { UIImage(systemName: $0) }
                content.textProperties.color = color
                content.imageProperties.tintColor = color
                return content.updated(for: state)
            },
            identifier: identifier,
            onSelect: isEnabled ? action : nil
        )
    }

    static func toggle(
        id: String,
        title: String,
        subtitle: String? = nil,
        isOn: Bool,
        isEnabled: Bool = true,
        identifier: String? = nil,
        onChange: @escaping (Bool) -> Void
    ) -> ListRow {
        control(id: id, title: title, subtitle: subtitle, make: { UISwitch() }) { (control: UISwitch) in
            if control.isOn != isOn { control.setOn(isOn, animated: control.window != nil) }
            control.isEnabled = isEnabled
            control.accessibilityLabel = title
            control.accessibilityIdentifier = identifier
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
        isEnabled: Bool = true,
        identifier: String? = nil,
        onChange: @escaping (Value) -> Void
    ) -> ListRow {
        control(id: id, title: title, make: {
            var configuration = UIButton.Configuration.plain()
            configuration.contentInsets = .init(top: 0, leading: 8, bottom: 0, trailing: 0)
            let button = UIButton(configuration: configuration)
            button.showsMenuAsPrimaryAction = true
            button.changesSelectionAsPrimaryAction = true
            return button
        }, update: { (button: UIButton) in
            button.isEnabled = isEnabled
            button.accessibilityLabel = title
            button.accessibilityValue = options.first { $0.value == selection }?.title
            button.accessibilityIdentifier = identifier
            button.menu = UIMenu(options: .singleSelection, children: options.map { option in
                UIAction(title: option.title, state: option.value == selection ? .on : .off) { _ in
                    onChange(option.value)
                }
            })
        })
    }

    static func date(
        id: String,
        title: String,
        date: Date,
        mode: UIDatePicker.Mode = .dateAndTime,
        range: (minimum: Date?, maximum: Date?) = (nil, nil),
        identifier: String? = nil,
        onChange: @escaping (Date) -> Void
    ) -> ListRow {
        control(id: id, title: title, make: {
            let picker = UIDatePicker()
            picker.preferredDatePickerStyle = .compact
            return picker
        }, update: { (picker: UIDatePicker) in
            picker.datePickerMode = mode
            picker.minimumDate = range.minimum
            picker.maximumDate = range.maximum
            if picker.date != date { picker.date = date }
            picker.accessibilityLabel = title
            picker.accessibilityIdentifier = identifier
            picker.onlyAction(for: .valueChanged) { [weak picker] in
                if let picker { onChange(picker.date) }
            }
        })
    }

    static func stepper(
        id: String,
        title: String,
        value: Int,
        range: ClosedRange<Int>,
        step: Int = 1,
        identifier: String? = nil,
        onChange: @escaping (Int) -> Void
    ) -> ListRow {
        control(id: id, title: title, make: { UIStepper() }, update: { (stepper: UIStepper) in
            stepper.minimumValue = Double(range.lowerBound)
            stepper.maximumValue = Double(range.upperBound)
            stepper.stepValue = Double(step)
            stepper.value = Double(value)
            stepper.accessibilityLabel = title
            stepper.accessibilityIdentifier = identifier
            stepper.onlyAction(for: .valueChanged) { [weak stepper] in
                if let stepper { onChange(Int(stepper.value)) }
            }
        })
    }

    static func textField(
        id: String,
        text: String,
        placeholder: String,
        isSecure: Bool = false,
        returnKey: UIReturnKeyType = .done,
        identifier: String? = nil,
        configure: @escaping (UITextField) -> Void = { _ in },
        onChange: @escaping (String) -> Void,
        onReturn: (() -> Void)? = nil,
        onEndEditing: (() -> Void)? = nil
    ) -> ListRow {
        ListRow(id: id, configuration: { _ in
            ViewConfiguration<FormTextField>(minimumHeight: Theme.minimumTarget) { field in
                field.isSecureTextEntry = isSecure
                field.returnKeyType = returnKey
                field.accessibilityIdentifier = identifier
                field.accessibilityLabel = placeholder
                field.onChange = onChange
                field.onReturn = onReturn
                field.onEndEditing = onEndEditing
                field.placeholder = placeholder
                configure(field)
                field.setTextIfNeeded(text)
            }
        })
    }

    static func textView(
        id: String,
        text: String,
        minimumHeight: CGFloat = 120,
        identifier: String? = nil,
        accessibilityLabel: String? = nil,
        onChange: @escaping (String) -> Void,
        onEndEditing: (() -> Void)? = nil
    ) -> ListRow {
        ListRow(id: id, configuration: { _ in
            ViewConfiguration<FormTextView>(minimumHeight: minimumHeight) { view in
                view.accessibilityIdentifier = identifier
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
        make: @escaping () -> Control,
        update: @escaping (Control) -> Void
    ) -> ListRow {
        ListRow(id: id, configuration: { _ in
            ViewConfiguration<TitledControlView<Control>>(
                insets: .init(top: 6, leading: 16, bottom: 6, trailing: 16),
                minimumHeight: Theme.minimumTarget,
                make: { TitledControlView(control: make()) },
                update: { view in
                    view.titleLabel.text = title
                    view.subtitleLabel.text = subtitle
                    view.subtitleLabel.isHidden = subtitle == nil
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

final class TitledControlView<Control: UIView>: UIStackView {
    let titleLabel = UILabel()
    let subtitleLabel = UILabel()
    let control: Control

    init(control: Control) {
        self.control = control
        super.init(frame: .zero)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.textColor = .secondaryLabel
        for label in [titleLabel, subtitleLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        labels.axis = .vertical
        labels.spacing = 2
        addArrangedSubview(labels)
        addArrangedSubview(control)
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        spacing = 12
        updateAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.updateAxis() }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        axis = stacks ? .vertical : .horizontal
        alignment = stacks ? .leading : .center
    }
}

final class FormTextField: UITextField, UITextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onReturn: (() -> Void)?
    var onEndEditing: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        clearButtonMode = .whileEditing
        delegate = self
        onlyAction(for: .editingChanged) { [weak self] in
            guard let self else { return }
            onChange?(text ?? "")
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Leaves marked text (an unfinished input-method composition) alone.
    func setTextIfNeeded(_ value: String) {
        guard text != value, markedTextRange == nil else { return }
        text = value
    }

    func textFieldShouldReturn(_: UITextField) -> Bool {
        if let onReturn { onReturn() } else { resignFirstResponder() }
        return false
    }

    func textFieldDidEndEditing(_: UITextField) {
        onEndEditing?()
    }
}

/// A text view that grows with its content.
final class FormTextView: UITextView, UITextViewDelegate {
    var onChange: ((String) -> Void)?
    var onEndEditing: (() -> Void)?

    init() {
        super.init(frame: .zero, textContainer: nil)
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        backgroundColor = .clear
        isScrollEnabled = false
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setTextIfNeeded(_ value: String) {
        guard text != value, markedTextRange == nil else { return }
        text = value
    }

    func textViewDidChange(_: UITextView) {
        onChange?(text)
        // The cell has to be measured again as the text grows.
        var ancestor = superview
        while let view = ancestor, view is UICollectionViewCell == false { ancestor = view.superview }
        (ancestor as? UICollectionViewCell)?.invalidateIntrinsicContentSize()
    }

    func textViewDidEndEditing(_: UITextView) {
        onEndEditing?()
    }
}
