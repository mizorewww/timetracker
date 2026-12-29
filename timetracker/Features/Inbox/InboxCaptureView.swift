import UIKit

/// The field that adds to the Inbox. It keeps the focus after adding, so
/// several thoughts can be typed in a row.
final class InboxCaptureView: UIStackView {
    private let field = FormTextField()
    private let addButton = UIButton(configuration: .bare)
    /// Returns whether the item was added.
    var onSubmit: ((String) -> Bool)?
    /// Receives the text after every change.
    var onType: ((String) -> Void)?
    /// True in the Inbox list so multiple items can be entered in a row; false
    /// in the quick-capture sheet which closes after submitting.
    var keepsFocusAfterSubmit = true

    /// What is typed but not added yet.
    var draft: String {
        get { field.text ?? "" }
        set {
            guard draft != newValue else { return }
            field.text = newValue
            updateButton()
        }
    }

    init() {
        super.init(frame: .zero)
        spacing = 12
        alignment = .center
        let plus = IconView()
        plus.configure(symbol: "plus.circle.fill", tint: .tintColor)
        plus.isUserInteractionEnabled = true
        plus.addGestureRecognizer(UITapGestureRecognizer(target: field, action: #selector(UIResponder.becomeFirstResponder)))

        field.placeholder = AppStrings.localized("inbox.addPlaceholder")
        field.accessibilityLabel = field.placeholder
        field.accessibilityHint = AppStrings.localized("inbox.capture.hint")
        field.accessibilityIdentifier = "inbox.capture.field"
        field.clearButtonMode = .never
        field.onChange = { [weak self] text in
            self?.updateButton()
            self?.onType?(text)
        }
        field.onReturn = { [weak self] in self?.submit() }

        addButton.configuration?.title = AppStrings.localized("inbox.capture.submit")
        addButton.configuration?.contentInsets = .init(top: 10, leading: 8, bottom: 10, trailing: 4)
        addButton.setContentHuggingPriority(.required, for: .horizontal)
        addButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        addButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget).isActive = true
        addButton.widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.minimumTarget).isActive = true
        addButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.submit() }
        for view in [plus, field, addButton] { addArrangedSubview(view) }
        updateButton()
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var title: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateButton() {
        addButton.isEnabled = title.isEmpty == false
    }

    private func submit() {
        guard title.isEmpty == false else {
            field.resignFirstResponder()
            return
        }
        if onSubmit?(title) == true {
            draft = ""
            onType?("")
            if keepsFocusAfterSubmit {
                field.becomeFirstResponder()
            } else {
                field.resignFirstResponder()
            }
        } else if keepsFocusAfterSubmit {
            field.becomeFirstResponder()
        }
    }
}
