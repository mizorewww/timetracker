import SnapKit
import UIKit

/// Minutes, as a number to type and a stepper beside it.
final class DurationField: UIStackView {
    var onChange: ((Int) -> Void)?
    private let field = FormTextField()
    private let stepper = UIStepper()

    init(title: String) {
        super.init(frame: .zero)
        let maximum = TaskEstimatePolicy.minuteRange.upperBound
        field.keyboardType = .numberPad
        field.maximumDigits = 4
        field.textAlignment = .center
        field.borderStyle = .roundedRect
        field.backgroundColor = .tertiarySystemFill
        field.inputAccessoryView = ListRow.doneBar(for: field)
        field.snp.makeConstraints { $0.width.greaterThanOrEqualTo(72) }
        field.onChange = { [weak self] text in
            self?.onChange?(min(text.compactMap(\.wholeNumberValue).reduce(0) { $0 * 10 + $1 }, maximum))
        }
        let unit = UILabel()
        unit.font = .preferredFont(forTextStyle: .subheadline)
        unit.textColor = .secondaryLabel
        unit.text = AppStrings.localized("timeline.editor.minutesUnit")
        unit.adjustsFontForContentSizeCategory = true
        (stepper.minimumValue, stepper.maximumValue, stepper.stepValue) = (5, Double(maximum), 5)
        stepper.onlyAction(for: .valueChanged) { [weak self] in
            guard let self else { return }
            // Read first: closing the keyboard may show the old value again.
            let minutes = Int(stepper.value)
            field.resignFirstResponder()
            onChange?(minutes)
        }
        (field.accessibilityLabel, stepper.accessibilityLabel) = (title, title)
        for view in [field, unit, stepper] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            addArrangedSubview(view)
        }
        alignment = .center
        spacing = 6
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(minutes: Int) {
        field.setTextIfNeeded(minutes == 0 ? "" : "\(minutes)")
        stepper.value = Double(max(5, minutes))
    }
}
