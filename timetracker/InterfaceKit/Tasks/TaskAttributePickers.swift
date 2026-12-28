import SnapKit
import UIKit

// MARK: - Sheet Helper

@MainActor
enum TaskAttributeSheetPresenter {
    static func present(_ content: UIViewController, from presenter: UIViewController) {
        let navigation = UINavigationController(rootViewController: content)
        navigation.modalPresentationStyle = .formSheet
        if let sheet = navigation.sheetPresentationController {
            let fit = UISheetPresentationController.Detent.custom(identifier: .init("attributePicker")) { context in
                let contentHeight = content.preferredContentSize.height
                let barHeight = navigation.navigationBar.frame.height > 0 ? navigation.navigationBar.frame.height : 52
                let desired = (contentHeight > 0 ? contentHeight : 420) + barHeight
                return min(desired, context.maximumDetentValue)
            }
            sheet.detents = [fit, .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        }
        presenter.present(navigation, animated: true)
    }
}

// MARK: - Start Day & Due Date Picker (UICalendarView + optional Time)

final class TaskDateAttributePickerViewController: UIViewController, UICalendarSelectionSingleDateDelegate {
    private let includesTime: Bool
    private let onSelect: (Date) -> Void

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let calendarView = UICalendarView()
    private let timeRow = UIStackView()
    private let timeLabel = UILabel()
    private let timeSwitch = UISwitch()
    private let timePicker = UIDatePicker()

    private var selectedDateComponents: DateComponents
    private var isTimeEnabled: Bool
    private var selectedTimeDate: Date

    init(
        title: String,
        initialDate: Date?,
        includesTime: Bool,
        initialTimeEnabled: Bool = false,
        onSelect: @escaping (Date) -> Void
    ) {
        self.includesTime = includesTime
        self.onSelect = onSelect

        let calendar = Calendar.current
        let baseDate = initialDate ?? Date()
        selectedDateComponents = calendar.dateComponents([.year, .month, .day], from: baseDate)
        if includesTime {
            if let initialDate {
                isTimeEnabled = initialTimeEnabled || TaskAttributeFormatter.hasExplicitDueTime(initialDate, calendar: calendar)
                selectedTimeDate = TaskAttributeFormatter.hasExplicitDueTime(initialDate, calendar: calendar)
                    ? initialDate
                    : (calendar.date(bySettingHour: 18, minute: 0, second: 0, of: baseDate) ?? baseDate)
            } else {
                isTimeEnabled = initialTimeEnabled
                selectedTimeDate = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: baseDate) ?? baseDate
            }
        } else {
            isTimeEnabled = false
            selectedTimeDate = baseDate
        }

        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        if includesTime {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                systemItem: .done,
                primaryAction: UIAction { [weak self] _ in self?.commitSelection() }
            )
        }

        calendarView.calendar = .current
        calendarView.locale = AppStrings.resolvedLocale(for: .autoupdatingCurrent)
        calendarView.fontDesign = .rounded
        let selection = UICalendarSelectionSingleDate(delegate: self)
        selection.selectedDate = selectedDateComponents
        calendarView.selectionBehavior = selection
        calendarView.visibleDateComponents = selectedDateComponents

        stack.axis = .vertical
        stack.spacing = 12
        stack.addArrangedSubview(calendarView)

        if includesTime {
            let separator = UIView()
            separator.backgroundColor = .separator
            separator.snp.makeConstraints { $0.height.equalTo(1 / max(traitCollection.displayScale, 1)) }
            stack.addArrangedSubview(separator)

            timeLabel.text = AppStrings.localized("task.attr.due.time")
            timeLabel.font = .preferredFont(forTextStyle: .body)
            timeLabel.adjustsFontForContentSizeCategory = true
            timeLabel.numberOfLines = 0

            timePicker.datePickerMode = .time
            timePicker.preferredDatePickerStyle = .compact
            timePicker.date = selectedTimeDate
            timePicker.accessibilityLabel = AppStrings.localized("task.attr.due.time")
            timePicker.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                selectedTimeDate = timePicker.date
            }, for: .valueChanged)

            timeSwitch.isOn = isTimeEnabled
            timeSwitch.accessibilityLabel = AppStrings.localized("task.attr.due.time")
            timeSwitch.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                isTimeEnabled = timeSwitch.isOn
                timePicker.hide(when: isTimeEnabled == false)
                updatePreferredSize()
            }, for: .valueChanged)

            timeRow.alignment = .center
            timeRow.spacing = 12
            timeRow.addArrangedSubview(timeLabel)
            timeRow.addArrangedSubview(timePicker)
            timeRow.addArrangedSubview(timeSwitch)
            timePicker.hide(when: isTimeEnabled == false)
            stack.addArrangedSubview(timeRow)
        }

        scrollView.pin(to: view)
        scrollView.addSubview(stack)
        stack.snp.makeConstraints { make in
            make.directionalEdges.equalTo(scrollView.contentLayoutGuide).inset(
                NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 20, trailing: 16)
            )
            make.width.equalTo(scrollView.frameLayoutGuide).offset(-32)
        }

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.updateTimeRowAxis()
            controller.updatePreferredSize()
        }
        updateTimeRowAxis()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredSize()
    }

    func dateSelection(_: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?) {
        guard let dateComponents else { return }
        selectedDateComponents = dateComponents
        if includesTime == false {
            commitSelection()
        }
    }

    private func commitSelection() {
        let calendar = Calendar.current
        guard let day = calendar.date(from: selectedDateComponents) else { return }
        let result: Date
        if includesTime {
            if isTimeEnabled {
                let timeParts = calendar.dateComponents([.hour, .minute], from: selectedTimeDate)
                result = calendar.date(
                    bySettingHour: timeParts.hour ?? 18,
                    minute: timeParts.minute ?? 0,
                    second: 0,
                    of: day
                ) ?? day
            } else {
                result = TaskAttributeFormatter.dateOnlyDueDate(for: day, calendar: calendar)
            }
        } else {
            result = calendar.startOfDay(for: day)
        }
        dismiss(animated: true) { [onSelect] in
            onSelect(result)
        }
    }

    private func updateTimeRowAxis() {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        timeRow.axis = isLarge ? .vertical : .horizontal
        timeRow.alignment = isLarge ? .leading : .center
    }

    private func updatePreferredSize() {
        let width = view.bounds.width > 0 ? view.bounds.width : 390
        let size = stack.systemLayoutSizeFitting(
            CGSize(width: width - 32, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let target = CGSize(width: 400, height: max(380, size.height + 28))
        if abs(preferredContentSize.height - target.height) > 2 {
            preferredContentSize = target
            navigationController?.sheetPresentationController?.invalidateDetents()
        }
    }
}

// MARK: - Reminder Date & Time Picker

final class TaskReminderPickerViewController: UIViewController {
    private let initialDate: Date
    private let onSelect: (Date) -> Void
    private let scrollView = UIScrollView()
    private let datePicker = UIDatePicker()

    init(initialDate: Date?, onSelect: @escaping (Date) -> Void) {
        self.initialDate = initialDate ?? TaskAttributeFormatter.laterTodayReminderDate()
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.localized("task.attr.remind.pickTitle")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.commit() }
        )

        datePicker.datePickerMode = .dateAndTime
        datePicker.preferredDatePickerStyle = .inline
        datePicker.date = initialDate
        datePicker.locale = AppStrings.resolvedLocale(for: .autoupdatingCurrent)
        datePicker.accessibilityLabel = AppStrings.localized("task.attr.remind.pickTitle")

        scrollView.pin(to: view)
        scrollView.addSubview(datePicker)
        datePicker.snp.makeConstraints { make in
            make.directionalEdges.equalTo(scrollView.contentLayoutGuide).inset(
                NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 20, trailing: 16)
            )
            make.width.equalTo(scrollView.frameLayoutGuide).offset(-32)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width > 0 ? view.bounds.width : 390
        let size = datePicker.systemLayoutSizeFitting(
            CGSize(width: width - 32, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let target = CGSize(width: 400, height: max(400, size.height + 28))
        if abs(preferredContentSize.height - target.height) > 2 {
            preferredContentSize = target
            navigationController?.sheetPresentationController?.invalidateDetents()
        }
    }

    private func commit() {
        let chosen = datePicker.date
        dismiss(animated: true) { [onSelect] in
            onSelect(chosen)
        }
    }
}

// MARK: - Estimate Duration Picker (UIDatePicker .countDownTimer)

final class TaskDurationPickerViewController: UIViewController {
    private let initialMinutes: Int
    private let onSelect: (Int) -> Void
    private let picker = UIDatePicker()
    private var hasAppliedInitialDuration = false

    init(initialMinutes: Int?, onSelect: @escaping (Int) -> Void) {
        self.initialMinutes = max(1, initialMinutes ?? 30)
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.localized("task.attr.estimate.pickTitle")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.commit() }
        )

        picker.datePickerMode = .countDownTimer
        picker.minuteInterval = 1
        picker.countDownDuration = TimeInterval(initialMinutes * 60)
        picker.accessibilityLabel = AppStrings.localized("task.attr.estimate.pickTitle")

        view.addSubview(picker)
        picker.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide).offset(8)
            make.horizontalEdges.equalTo(view.safeAreaLayoutGuide).inset(16)
            make.bottom.lessThanOrEqualTo(view.safeAreaLayoutGuide).inset(16)
        }
        preferredContentSize = CGSize(width: 360, height: 240)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard hasAppliedInitialDuration == false else { return }
        hasAppliedInitialDuration = true
        // UIKit's countDownTimer wheel can ignore a pre-layout value unless
        // applied again once mounted.
        picker.countDownDuration = TimeInterval(initialMinutes * 60)
    }

    private func commit() {
        let minutes = max(1, Int((picker.countDownDuration / 60).rounded()))
        dismiss(animated: true) { [onSelect] in
            onSelect(minutes)
        }
    }
}

// MARK: - Custom Recurrence Picker (UIPickerView + weekday checkboxes + next date)

final class CustomRecurrenceViewController: UIViewController, UIPickerViewDataSource, UIPickerViewDelegate {
    private static let intervalValues = Array(1 ... 99)
    private static let cadences: [TaskRecurrenceCadence] = [.daily, .weekly, .monthly]
    /// Display Monday through Sunday; bit index 0 is Sunday.
    private static let displayWeekdayBits = [1, 2, 3, 4, 5, 6, 0]

    private var draft: TaskRecurrenceDraft
    private let anchorDate: Date
    private let onSelect: (TaskRecurrenceDraft) -> Void

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let picker = UIPickerView()
    private let weekdaysContainer = UIStackView()
    private let weekdayScroll = UIScrollView()
    private let weekdayStack = UIStackView()
    private var weekdayButtons: [Int: UIButton] = [:]
    private let nextDateLabel = UILabel()

    init(
        initial: TaskRecurrenceDraft?,
        anchorDate: Date,
        onSelect: @escaping (TaskRecurrenceDraft) -> Void
    ) {
        self.anchorDate = anchorDate
        self.onSelect = onSelect
        if var existing = initial?.normalized() {
            existing.isEnabled = true
            draft = existing
        } else {
            draft = TaskRecurrenceDraft(cadence: .daily, interval: 1, weekdayMask: 0, startingAt: anchorDate)
        }
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.localized("task.attr.repeat.customTitle")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.commit() }
        )

        picker.dataSource = self
        picker.delegate = self
        picker.selectRow(max(0, min(draft.interval - 1, Self.intervalValues.count - 1)), inComponent: 0, animated: false)
        if let cadenceIndex = Self.cadences.firstIndex(of: draft.cadence) {
            picker.selectRow(cadenceIndex, inComponent: 1, animated: false)
        }

        buildWeekdaySelector()

        nextDateLabel.font = .preferredFont(forTextStyle: .subheadline)
        nextDateLabel.textColor = .secondaryLabel
        nextDateLabel.textAlignment = .center
        nextDateLabel.numberOfLines = 0
        nextDateLabel.adjustsFontForContentSizeCategory = true

        stack.axis = .vertical
        stack.spacing = 16
        stack.addArrangedSubview(picker)
        stack.addArrangedSubview(weekdaysContainer)
        stack.addArrangedSubview(nextDateLabel)

        scrollView.pin(to: view)
        scrollView.addSubview(stack)
        stack.snp.makeConstraints { make in
            make.directionalEdges.equalTo(scrollView.contentLayoutGuide).inset(
                NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 20, trailing: 16)
            )
            make.width.equalTo(scrollView.frameLayoutGuide).offset(-32)
        }

        if draft.cadence == .weekly, draft.weekdayMask == 0 {
            draft.weekdayMask = defaultWeekdayBit()
        }
        refreshUI()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredSize()
    }

    private func buildWeekdaySelector() {
        var displayCalendar = Calendar(identifier: .gregorian)
        displayCalendar.locale = AppStrings.resolvedLocale(for: .autoupdatingCurrent)
        let shortSymbols = displayCalendar.shortStandaloneWeekdaySymbols
        let fullSymbols = displayCalendar.standaloneWeekdaySymbols

        weekdayStack.axis = .horizontal
        weekdayStack.spacing = 6
        weekdayStack.distribution = .fillEqually

        for bit in Self.displayWeekdayBits {
            let button = UIButton(configuration: .tinted())
            button.accessibilityLabel = fullSymbols.indices.contains(bit) ? fullSymbols[bit] : ""
            button.snp.makeConstraints { make in
                make.height.greaterThanOrEqualTo(Theme.minimumTarget)
                make.width.greaterThanOrEqualTo(Theme.minimumTarget)
            }
            button.addAction(UIAction { [weak self] _ in
                self?.toggleWeekday(bit: bit)
            }, for: .primaryActionTriggered)
            weekdayButtons[bit] = button
            weekdayStack.addArrangedSubview(button)
            if shortSymbols.indices.contains(bit) {
                var config = button.configuration ?? .tinted()
                config.title = shortSymbols[bit]
                config.cornerStyle = .capsule
                config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6)
                config.titleLineBreakMode = .byClipping
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var attributes = incoming
                    attributes.font = Theme.font(.footnote, weight: .semibold)
                    return attributes
                }
                button.configuration = config
            }
        }

        weekdayScroll.showsHorizontalScrollIndicator = false
        weekdayScroll.delaysContentTouches = false
        weekdayScroll.addSubview(weekdayStack)
        weekdayStack.snp.makeConstraints { make in
            make.directionalEdges.equalTo(weekdayScroll.contentLayoutGuide)
            make.height.equalTo(weekdayScroll.frameLayoutGuide)
            make.width.greaterThanOrEqualTo(weekdayScroll.frameLayoutGuide)
        }

        let heading = UILabel()
        heading.text = AppStrings.localized("task.attr.repeat.weekdaysLabel")
        heading.font = .preferredFont(forTextStyle: .footnote)
        heading.textColor = .secondaryLabel
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0

        weekdaysContainer.axis = .vertical
        weekdaysContainer.spacing = 8
        weekdaysContainer.addArrangedSubview(heading)
        weekdaysContainer.addArrangedSubview(weekdayScroll)
    }

    private func defaultWeekdayBit() -> Int {
        let weekday = Calendar.current.component(.weekday, from: anchorDate) - 1
        return 1 << max(0, min(6, weekday))
    }

    private func toggleWeekday(bit: Int) {
        let mask = 1 << bit
        let next = draft.weekdayMask ^ mask
        // Keep at least one weekday checked.
        guard next != 0 else { return }
        draft.weekdayMask = next
        UISelectionFeedbackGenerator().selectionChanged()
        refreshUI()
    }

    private func refreshUI() {
        let isWeekly = draft.cadence == .weekly
        weekdaysContainer.hide(when: isWeekly == false)

        for (bit, button) in weekdayButtons {
            let isSelected = (draft.weekdayMask & (1 << bit)) != 0
            var config = isSelected ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
            config.title = button.configuration?.title
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6)
            config.titleLineBreakMode = .byClipping
            config.titleTextAttributesTransformer = button.configuration?.titleTextAttributesTransformer
            if isSelected {
                config.baseBackgroundColor = UIColor(resource: .accent)
                config.baseForegroundColor = .white
            } else {
                config.baseBackgroundColor = .secondarySystemFill
                config.baseForegroundColor = .label
            }
            button.configuration = config
            button.accessibilityTraits = isSelected ? [.button, .selected] : .button
        }

        nextDateLabel.text = TaskAttributeFormatter.nextOccurrenceLine(for: draft)
        updatePreferredSize()
    }

    private func updatePreferredSize() {
        let width = view.bounds.width > 0 ? view.bounds.width : 390
        let size = stack.systemLayoutSizeFitting(
            CGSize(width: width - 32, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let target = CGSize(width: 400, height: max(260, size.height + 28))
        if abs(preferredContentSize.height - target.height) > 2 {
            preferredContentSize = target
            navigationController?.sheetPresentationController?.invalidateDetents()
        }
    }

    private func commit() {
        var result = draft.normalized()
        result.isEnabled = true
        dismiss(animated: true) { [onSelect] in
            onSelect(result)
        }
    }

    // MARK: - UIPickerViewDataSource / UIPickerViewDelegate

    func numberOfComponents(in _: UIPickerView) -> Int {
        2
    }

    func pickerView(_: UIPickerView, numberOfRowsInComponent component: Int) -> Int {
        component == 0 ? Self.intervalValues.count : Self.cadences.count
    }

    func pickerView(_: UIPickerView, titleForRow row: Int, forComponent component: Int) -> String? {
        if component == 0 {
            let value = Self.intervalValues[row]
            return String(format: AppStrings.localized("task.attr.repeat.everyNFormat"), value)
        }
        let cadence = Self.cadences[row]
        let key: String = switch cadence {
        case .daily: draft.interval == 1 ? "task.attr.repeat.unit.day" : "task.attr.repeat.unit.days"
        case .weekly: draft.interval == 1 ? "task.attr.repeat.unit.week" : "task.attr.repeat.unit.weeks"
        case .monthly: draft.interval == 1 ? "task.attr.repeat.unit.month" : "task.attr.repeat.unit.months"
        }
        return AppStrings.localized(key)
    }

    func pickerView(_ pickerView: UIPickerView, didSelectRow row: Int, inComponent component: Int) {
        if component == 0 {
            draft.interval = Self.intervalValues[row]
            pickerView.reloadComponent(1)
        } else {
            let nextCadence = Self.cadences[row]
            draft.cadence = nextCadence
            if nextCadence == .weekly, draft.weekdayMask == 0 {
                draft.weekdayMask = defaultWeekdayBit()
            } else if nextCadence != .weekly {
                draft.weekdayMask = 0
            }
        }
        refreshUI()
    }
}
