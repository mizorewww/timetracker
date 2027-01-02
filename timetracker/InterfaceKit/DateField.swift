import GameController
import SnapKit
import UIKit

/// A day, a time or both as buttons that open a picker. It looks like a compact
/// `UIDatePicker`, whose overlay lets the tap that closes it through to what lies
/// below, such as a button that deletes. A popover keeps that tap.
final class DateField: UIStackView {
    private let buttons: [(mode: UIDatePicker.Mode, button: UIButton)]
    private var date = Date()
    private var range: (minimum: Date?, maximum: Date?) = (nil, nil)
    private var onChange: ((Date) -> Void)?

    init(mode: UIDatePicker.Mode) {
        buttons = (mode == .dateAndTime ? [.date, .time] : [mode]).map { ($0, UIButton(configuration: .gray())) }
        super.init(frame: .zero)
        spacing = 6
        for (mode, button) in buttons {
            button.configuration?.cornerStyle = .capsule
            button.configuration?.baseForegroundColor = .label
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.addAction(UIAction { [weak self, weak button] _ in
                if let self, let button { open(mode, from: button) }
            }, for: .primaryActionTriggered)
            addArrangedSubview(button)
        }
        updateAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (field: Self, _) in field.updateAxis() }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        title: String, date: Date, range: (minimum: Date?, maximum: Date?) = (nil, nil), onChange: @escaping (Date) -> Void
    ) {
        (self.date, self.range, self.onChange) = (date, range, onChange)
        for (mode, button) in buttons {
            let text = mode == .time ? TimeDisplayFormatter.hourMinute(date) : date.formatted(date: .abbreviated, time: .omitted)
            button.configuration?.title = text
            button.accessibilityLabel = title
            button.accessibilityValue = text
        }
    }

    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        (axis, alignment) = stacks ? (.vertical, .leading) : (.horizontal, .fill)
    }

    private func open(_ mode: UIDatePicker.Mode, from button: UIButton) {
        window?.endEditing(true)
        DatePopover(mode: mode, date: date, range: range) { [weak self] in self?.onChange?($0) }.present(from: button)
    }
}

/// A calendar, or the wheels of a time. It stays open like the system's own,
/// because turning to another month chooses a day as well.
final class DatePopover: UIViewController, UIPopoverPresentationControllerDelegate {
    private let picker = UIDatePicker()

    init(
        mode: UIDatePicker.Mode, date: Date, range: (minimum: Date?, maximum: Date?), onSelect: @escaping (Date) -> Void
    ) {
        super.init(nibName: nil, bundle: nil)
        picker.datePickerMode = mode
        picker.preferredDatePickerStyle = mode == .time ? .wheels : .inline
        (picker.minimumDate, picker.maximumDate) = range
        picker.date = date
        picker.onlyAction(for: .valueChanged) { [weak self] in
            if let self { onSelect(picker.date) }
        }
        modalPresentationStyle = .popover
        preferredContentSize = mode == .time ? CGSize(width: 240, height: 204) : CGSize(width: 344, height: 364)
        popoverPresentationController?.delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(picker)
        picker.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide).inset(12) }
    }

    /// With a keyboard the digits of a time go in at once.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if picker.datePickerMode == .time, GCKeyboard.coalesced != nil { picker.becomeFirstResponder() }
    }

    func present(from button: UIButton) {
        popoverPresentationController?.sourceItem = button
        button.window?.rootViewController?.topmostPresented.present(self, animated: true)
    }

    func adaptivePresentationStyle(
        for _: UIPresentationController,
        traitCollection _: UITraitCollection
    ) -> UIModalPresentationStyle {
        .none
    }
}
