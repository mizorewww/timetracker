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
    private let picker: UIView
    private let onClose: () -> Void

    init(
        mode: UIDatePicker.Mode, date: Date, range: (minimum: Date?, maximum: Date?), onSelect: @escaping (Date) -> Void
    ) {
        if mode == .time {
            let wheels = TimeWheels(date: date, range: range, onSelect: onSelect)
            (picker, onClose) = (wheels, wheels.stop)
        } else {
            let calendar = UIDatePicker()
            calendar.datePickerMode = mode
            calendar.preferredDatePickerStyle = .inline
            (calendar.minimumDate, calendar.maximumDate) = range
            calendar.date = date
            calendar.onlyAction(for: .valueChanged) { [weak calendar] in
                if let calendar { onSelect(calendar.date) }
            }
            (picker, onClose) = (calendar, {})
        }
        super.init(nibName: nil, bundle: nil)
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

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        onClose()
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

/// The wheels of a time. Those of `UIDatePicker` say nothing of what they show until they stop.
private final class TimeWheels: UIPickerView, UIPickerViewDataSource, UIPickerViewDelegate {
    private enum Wheel { case hour, minute, period }

    /// So many turns of a wheel that nobody comes to its end.
    private static let turns = 200
    private static let calendar = Calendar.autoupdatingCurrent
    private static let pattern = DateFormatter.dateFormat(fromTemplate: "jmm", options: 0, locale: .autoupdatingCurrent) ?? "HH:mm"

    private let wheels: [Wheel]
    private let range: (minimum: Date?, maximum: Date?)
    private let onSelect: (Date) -> Void
    private var date: Date

    init(date: Date, range: (minimum: Date?, maximum: Date?), onSelect: @escaping (Date) -> Void) {
        let order: [(wheel: Wheel, letters: CharacterSet)] = [
            (.hour, CharacterSet(charactersIn: "HhKk")), (.minute, CharacterSet(charactersIn: "m")), (.period, CharacterSet(charactersIn: "a")),
        ]
        wheels = order.compactMap { wheel, letters in Self.pattern.rangeOfCharacter(from: letters).map { (wheel, $0.lowerBound) } }
            .sorted { $0.1 < $1.1 }.map(\.0)
        (self.date, self.range, self.onSelect) = (date, range, onSelect)
        super.init(frame: .zero)
        (dataSource, delegate) = (self, self)
        show()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Leaves a wheel that still turns where it is, and takes that.
    func stop() {
        for component in wheels.indices { selectRow(selectedRow(inComponent: component), inComponent: component, animated: false) }
        select()
    }

    private func select() {
        guard let shown = Self.calendar.date(bySettingHour: hour, minute: row(of: .minute) % 60, second: 0, of: date) else { return }
        let next = min(max(shown, range.minimum ?? shown), range.maximum ?? shown)
        guard Self.calendar.isDate(next, equalTo: date, toGranularity: .minute) == false || next != shown else { return }
        date = next
        show()
        onSelect(next)
    }

    private var hour: Int {
        let hour = row(of: .hour) % 24
        // All 24 hours are on their wheel, so that they pass from morning to afternoon by themselves.
        guard wheels.contains(.period), row(of: .period) != Self.calendar.component(.hour, from: date) / 12 else { return hour }
        return hour % 12 + row(of: .period) * 12
    }

    private func row(of wheel: Wheel) -> Int {
        wheels.firstIndex(of: wheel).map(selectedRow) ?? 0
    }

    /// At once: on its way, a wheel would be read as turned by hand.
    private func show() {
        let time = Self.calendar.dateComponents([.hour, .minute], from: date)
        for (component, wheel) in wheels.enumerated() {
            let (value, count) = switch wheel {
            case .hour: (time.hour ?? 0, 24)
            case .minute: (time.minute ?? 0, 60)
            case .period: ((time.hour ?? 0) / 12, 2)
            }
            let row = selectedRow(inComponent: component)
            guard window == nil || row % count != value else { continue }
            let turn = wheel == .period ? 0 : (window == nil ? Self.turns / 2 : row / count) * count
            selectRow(turn + value, inComponent: component, animated: false)
        }
    }

    func numberOfComponents(in _: UIPickerView) -> Int { wheels.count }

    func pickerView(_: UIPickerView, numberOfRowsInComponent component: Int) -> Int {
        switch wheels[component] {
        case .hour: 24 * Self.turns
        case .minute: 60 * Self.turns
        case .period: 2
        }
    }

    func pickerView(_: UIPickerView, titleForRow row: Int, forComponent component: Int) -> String? {
        switch wheels[component] {
        case .hour where wheels.contains(.period): ((row + 11) % 12 + 1).formatted(.number)
        case .hour: (row % 24).formatted(.number.precision(.integerLength(Self.pattern.contains("HH") ? 2... : 1...)))
        case .minute: (row % 60).formatted(.number.precision(.integerLength(2)))
        case .period: row == 0 ? Self.calendar.amSymbol : Self.calendar.pmSymbol
        }
    }

    func pickerView(_: UIPickerView, rowHeightForComponent _: Int) -> CGFloat { 32 }

    func pickerView(_: UIPickerView, didSelectRow _: Int, inComponent _: Int) { select() }
}
