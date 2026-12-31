import SnapKit
import UIKit

/// A number to type and a stepper beside it. An empty field reports 0.
final class NumberStepperField: UIStackView {
    var onChange: ((Int) -> Void)?
    private let field = FormTextField()
    private let stepper = UIStepper()

    static func minutes(title: String) -> NumberStepperField {
        NumberStepperField(
            title: title, range: 5 ... TaskEstimatePolicy.minuteRange.upperBound, step: 5,
            unit: AppStrings.localized("timeline.editor.minutesUnit")
        )
    }

    /// Only the stepper keeps to the lower end of `range`.
    init(title: String, range: ClosedRange<Int>, step: Int = 1, unit: String? = nil) {
        super.init(frame: .zero)
        field.keyboardType = .numberPad
        // It is chosen whole, and there a tap on the number would meet the button.
        field.clearButtonMode = .never
        field.maximumDigits = String(range.upperBound).count
        field.textAlignment = .center
        field.borderStyle = .roundedRect
        field.backgroundColor = .tertiarySystemFill
        field.inputAccessoryView = ListRow.doneBar(for: field)
        field.snp.makeConstraints { $0.width.greaterThanOrEqualTo(72) }
        field.onChange = { [weak self] text in
            self?.onChange?(min(text.compactMap(\.wholeNumberValue).reduce(0) { $0 * 10 + $1 }, range.upperBound))
        }
        let unitLabel = UILabel()
        unitLabel.font = .preferredFont(forTextStyle: .subheadline)
        unitLabel.textColor = .secondaryLabel
        unitLabel.text = unit
        unitLabel.isHidden = unit == nil
        unitLabel.adjustsFontForContentSizeCategory = true
        (stepper.minimumValue, stepper.maximumValue) = (Double(range.lowerBound), Double(range.upperBound))
        stepper.stepValue = Double(step)
        stepper.onlyAction(for: .valueChanged) { [weak self] in
            guard let self else { return }
            let value = Int(stepper.value)
            field.text = "\(value)"
            if field.isEditing { field.selectAll(nil) }
            onChange?(value)
        }
        (field.accessibilityLabel, stepper.accessibilityLabel) = (title, title)
        for view in [field, unitLabel, stepper] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            addArrangedSubview(view)
        }
        alignment = .center
        spacing = 6
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Opens the keyboard with a sheet that is no higher than this field needs, and keeps it open. The sheet
    /// stands on the keyboard, so that the field would move away from the finger if it opened or closed later.
    func beginEditing() {
        field.inputAccessoryView = nil
        field.becomeFirstResponder()
    }

    func show(_ value: Int) {
        field.setTextIfNeeded(value == 0 ? "" : "\(value)")
        stepper.value = max(stepper.minimumValue, Double(value))
    }
}
