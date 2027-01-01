import SnapKit
import UIKit

// MARK: - Sheet Helper

@MainActor
enum TaskAttributeSheetPresenter {
    static func present(_ content: TaskAttributeSheetViewController, from presenter: UIViewController) {
        let navigation = UINavigationController(rootViewController: content)
        navigation.modalPresentationStyle = .formSheet
        navigation.presentationController?.delegate = content
        if let sheet = navigation.sheetPresentationController {
            let fit = UISheetPresentationController.Detent.custom(identifier: .init("attributePicker")) { context in
                let contentHeight = content.preferredContentSize.height
                let barHeight = navigation.navigationBar.frame.height > 0 ? navigation.navigationBar.frame.height : 52
                let desired = (contentHeight > 0 ? contentHeight : 420) + barHeight
                return min(desired, context.maximumDetentValue)
            }
            sheet.detents = [fit]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(navigation, animated: true)
    }

    static func updatePreferredSize(
        of controller: UIViewController,
        fitting contentView: UIView,
        minimumHeight: CGFloat
    ) {
        let width = controller.view.bounds.width > 0 ? controller.view.bounds.width : 390
        let size = contentView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let target = CGSize(width: 400, height: max(minimumHeight, size.height))
        if abs(controller.preferredContentSize.height - target.height) > 2 {
            controller.preferredContentSize = target
            controller.navigationController?.sheetPresentationController?.invalidateDetents()
        }
    }
}

/// A sheet that sets one attribute. Closing it in any way but Cancel keeps what was changed.
class TaskAttributeSheetViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
    var isChanged = false

    /// Hands over the value.
    func save() {}

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            dismiss(animated: true) { self.save() }
        })
    }

    func presentationControllerDidDismiss(_: UIPresentationController) {
        if isChanged { save() }
    }

    func scrollAttributeContent(_ content: UIStackView) {
        let scrollView = UIScrollView()
        scrollView.pin(to: view)
        scrollView.addSubview(content)
        content.isLayoutMarginsRelativeArrangement = true
        content.insetsLayoutMarginsFromSafeArea = false
        content.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 20, trailing: 16)
        content.snp.makeConstraints { make in
            make.edges.equalTo(scrollView.contentLayoutGuide)
            make.width.equalTo(scrollView.frameLayoutGuide)
        }
    }
}

// MARK: - Start Day, Due Date & Reminder Picker (UICalendarView + Time)

final class TaskDateAttributePickerViewController: TaskAttributeSheetViewController, UICalendarSelectionSingleDateDelegate {
    enum Time: Equatable {
        case none
        /// With a switch, which a date that has a time turns on.
        case optional(isOn: Bool)
        case required
        /// The day stays as it is.
        case only
    }

    private let time: Time
    private let onSelect: (Date) -> Void

    private let stack = UIStackView()
    private let calendarView = UICalendarView()
    private let timeRow = TitledControlView(control: DateField(mode: .time))
    private let timeSwitch = UISwitch()
    /// Keeps its place, so that the sheet does not move under the finger.
    private let pastLabel = UILabel()

    /// Nothing is chosen until a day is tapped, so that choosing today shows.
    private var selectedDay: DateComponents?
    private var isTimeEnabled: Bool
    private var selectedTimeDate: Date

    init(
        title: String,
        initialDate: Date?,
        time: Time = .none,
        onSelect: @escaping (Date) -> Void
    ) {
        self.time = time
        self.onSelect = onSelect

        let calendar = Calendar.current
        let baseDate = initialDate ?? Date()
        let hasTime = initialDate.map { time == .required || TaskAttributeFormatter.hasExplicitDueTime($0, calendar: calendar) } ?? false
        isTimeEnabled = time != .none && (hasTime || time != .optional(isOn: false))
        selectedDay = initialDate == nil && isTimeEnabled == false
            ? nil : calendar.dateComponents([.year, .month, .day], from: baseDate)
        selectedTimeDate = hasTime ? baseDate : calendar.date(bySettingHour: 18, minute: 0, second: 0, of: baseDate) ?? baseDate

        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem?.isEnabled = selectedDay != nil

        calendarView.calendar = .current
        calendarView.locale = AppStrings.resolvedLocale
        calendarView.fontDesign = .rounded
        let selection = UICalendarSelectionSingleDate(delegate: self)
        selection.selectedDate = selectedDay
        calendarView.selectionBehavior = selection
        if let selectedDay { calendarView.visibleDateComponents = selectedDay }

        stack.axis = .vertical
        stack.spacing = 12
        if time != .only { stack.addArrangedSubview(calendarView) }

        if time != .none {
            let separator = UIView()
            separator.backgroundColor = .separator
            separator.snp.makeConstraints { $0.height.equalTo(1 / max(traitCollection.displayScale, 1)) }
            if time != .only { stack.addArrangedSubview(separator) }

            timeRow.titleLabel.text = AppStrings.localized("task.attr.due.time")
            showTime()

            timeSwitch.isOn = isTimeEnabled
            timeSwitch.accessibilityLabel = AppStrings.localized("task.attr.due.time")
            timeSwitch.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                isTimeEnabled = timeSwitch.isOn
                if isTimeEnabled, selectedDay == nil {
                    // A time needs a day.
                    choose(Calendar.current.dateComponents([.year, .month, .day], from: Date()))
                    selection.selectedDate = selectedDay
                }
                isChanged = selectedDay != nil
                timeRow.control.alpha = isTimeEnabled ? 1 : 0
            }, for: .valueChanged)

            if case .optional = time { timeRow.addArrangedSubview(timeSwitch) }
            // It keeps its place, so that the switch does too.
            timeRow.control.alpha = isTimeEnabled ? 1 : 0
            stack.addArrangedSubview(timeRow)
        }
        if time == .required {
            pastLabel.text = AppStrings.localized("task.attr.remind.past")
            pastLabel.font = .preferredFont(forTextStyle: .subheadline)
            pastLabel.textColor = Theme.conflict
            pastLabel.textAlignment = .right
            pastLabel.adjustsFontForContentSizeCategory = true
            pastLabel.numberOfLines = 0
            stack.addArrangedSubview(pastLabel)
            showPast()
        }

        scrollAttributeContent(stack)

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            TaskAttributeSheetPresenter.updatePreferredSize(of: controller, fitting: controller.stack, minimumHeight: controller.minimumHeight)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        TaskAttributeSheetPresenter.updatePreferredSize(of: self, fitting: stack, minimumHeight: minimumHeight)
    }

    private var minimumHeight: CGFloat { time == .only ? 100 : 380 }

    func dateSelection(_ selection: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?) {
        if let dateComponents {
            choose(dateComponents)
        } else {
            // The calendar clears a chosen day that is tapped again.
            selection.selectedDate = selectedDay
        }
    }

    private func showTime() {
        timeRow.control.configure(title: AppStrings.localized("task.attr.due.time"), date: selectedTimeDate) { [weak self] in
            self?.selectedTimeDate = $0
            self?.isChanged = true
            self?.showTime()
            self?.showPast()
        }
    }

    private func showPast() {
        let isPast = TaskAttributeFormatter.isReminderPast(result)
        pastLabel.alpha = isPast ? 1 : 0
        pastLabel.accessibilityElementsHidden = isPast == false
    }

    private func choose(_ day: DateComponents) {
        selectedDay = day
        isChanged = true
        navigationItem.rightBarButtonItem?.isEnabled = true
        showPast()
    }

    private var result: Date? {
        let calendar = Calendar.current
        guard let day = selectedDay.flatMap(calendar.date(from:)) else { return nil }
        let parts = calendar.dateComponents([.hour, .minute], from: selectedTimeDate)
        return switch time {
        case .none: calendar.startOfDay(for: day)
        case .optional where isTimeEnabled == false: TaskAttributeFormatter.dateOnlyDueDate(for: day, calendar: calendar)
        case .optional, .required, .only:
            calendar.date(bySettingHour: parts.hour ?? 18, minute: parts.minute ?? 0, second: 0, of: day) ?? day
        }
    }

    override func save() {
        if let result { onSelect(result) }
    }
}

// MARK: - Estimate Duration

final class TaskDurationPickerViewController: TaskAttributeSheetViewController {
    private var minutes: Int
    private let clearTitle: String?
    private let onSelect: (Int?) -> Void
    private let row = TitledControlView(control: NumberStepperField.minutes(title: AppStrings.localized("task.attr.estimate.pickTitle")))
    private let stack = UIStackView()

    /// `clearTitle` offers to have none, for a place without a menu that does.
    init(initialMinutes: Int?, subtitle: String? = nil, clearTitle: String? = nil, onSelect: @escaping (Int?) -> Void) {
        minutes = initialMinutes ?? 30
        self.clearTitle = clearTitle
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
        row.subtitleLabel.text = subtitle
        title = AppStrings.localized("task.attr.estimate.pickTitle")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        row.titleLabel.text = AppStrings.localized("timeline.editor.duration")
        row.control.show(minutes)
        row.control.onChange = { [weak self] in
            guard let self else { return }
            minutes = $0
            row.control.show($0)
            isChanged = $0 > 0
            navigationItem.rightBarButtonItem?.isEnabled = $0 > 0
        }
        stack.axis = .vertical
        stack.spacing = 12
        stack.addArrangedSubview(row)
        if let clearTitle {
            let clear = UIButton(configuration: .plain(), primaryAction: UIAction(title: clearTitle) { [weak self] _ in
                guard let self else { return }
                dismiss(animated: true) { self.onSelect(nil) }
            })
            clear.configuration?.baseForegroundColor = .systemRed
            clear.snp.makeConstraints { $0.height.greaterThanOrEqualTo(Theme.minimumTarget) }
            stack.addArrangedSubview(clear)
        }
        scrollAttributeContent(stack)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        row.control.beginEditing()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        TaskAttributeSheetPresenter.updatePreferredSize(of: self, fitting: stack, minimumHeight: 100)
    }

    override func save() {
        onSelect(minutes)
    }
}

// MARK: - Custom Recurrence Picker (interval + unit + next date + weekday checkboxes)

final class CustomRecurrenceViewController: TaskAttributeSheetViewController {
    private static let cadences: [TaskRecurrenceCadence] = [.daily, .weekly, .monthly]
    /// Display Monday through Sunday; bit index 0 is Sunday.
    private static let displayWeekdayBits = [1, 2, 3, 4, 5, 6, 0]

    private var draft: TaskRecurrenceDraft
    private let anchorDate: Date
    private let settledDayKey: String?
    private let onSelect: (TaskRecurrenceDraft) -> Void

    private let stack = UIStackView()
    private let intervalRow = TitledControlView(
        control: NumberStepperField(title: AppStrings.localized("task.attr.repeat.every"), range: 1 ... 99)
    )
    private let cadenceControl = SegmentedControl(items: cadences.map { _ in "" })
    private let weekdaysContainer = UIStackView()
    private let weekdayScroll = UIScrollView()
    private let weekdayStack = UIStackView()
    private var weekdayButtons: [Int: UIButton] = [:]
    private let nextDateLabel = UILabel()

    init(
        initial: TaskRecurrenceDraft?,
        anchorDate: Date,
        settledDayKey: String?,
        onSelect: @escaping (TaskRecurrenceDraft) -> Void
    ) {
        self.anchorDate = anchorDate
        self.settledDayKey = settledDayKey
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
        intervalRow.titleLabel.text = AppStrings.localized("task.attr.repeat.every")
        intervalRow.control.onChange = { [weak self] in
            self?.draft.interval = $0
            self?.didChange()
        }
        cadenceControl.accessibilityLabel = AppStrings.localized("task.attr.repeat")
        cadenceControl.selectedSegmentIndex = Self.cadences.firstIndex(of: draft.cadence) ?? 0
        cadenceControl.snp.makeConstraints { $0.height.greaterThanOrEqualTo(Theme.minimumTarget) }
        cadenceControl.onlyAction(for: .valueChanged) { [weak self] in
            guard let self else { return }
            draft.cadence = Self.cadences[cadenceControl.selectedSegmentIndex]
            draft.weekdayMask = draft.cadence == .weekly ? defaultWeekdayBit() : 0
            didChange()
        }

        buildWeekdaySelector()

        nextDateLabel.font = .preferredFont(forTextStyle: .subheadline)
        nextDateLabel.textColor = .secondaryLabel
        nextDateLabel.textAlignment = .center
        nextDateLabel.numberOfLines = 0
        nextDateLabel.adjustsFontForContentSizeCategory = true

        stack.axis = .vertical
        stack.spacing = 16
        stack.addArrangedSubview(intervalRow)
        stack.addArrangedSubview(cadenceControl)
        stack.addArrangedSubview(nextDateLabel)
        stack.addArrangedSubview(weekdaysContainer)

        scrollAttributeContent(stack)

        if draft.cadence == .weekly, draft.weekdayMask == 0 {
            draft.weekdayMask = defaultWeekdayBit()
        }
        refreshUI()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        intervalRow.control.beginEditing()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        TaskAttributeSheetPresenter.updatePreferredSize(of: self, fitting: stack, minimumHeight: 260)
    }

    private func buildWeekdaySelector() {
        var displayCalendar = Calendar(identifier: .gregorian)
        displayCalendar.locale = AppStrings.resolvedLocale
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
        didChange()
    }

    private func didChange() {
        // Without a number there is nothing to save.
        isChanged = draft.interval > 0
        navigationItem.rightBarButtonItem?.isEnabled = isChanged
        refreshUI()
    }

    private func unitTitle(of cadence: TaskRecurrenceCadence) -> String {
        let key: String = switch cadence {
        case .daily: draft.interval == 1 ? "task.attr.repeat.unit.day" : "task.attr.repeat.unit.days"
        case .weekly: draft.interval == 1 ? "task.attr.repeat.unit.week" : "task.attr.repeat.unit.weeks"
        case .monthly: draft.interval == 1 ? "task.attr.repeat.unit.month" : "task.attr.repeat.unit.months"
        }
        return AppStrings.localized(key)
    }

    private func refreshUI() {
        intervalRow.control.show(draft.interval)
        for (index, cadence) in Self.cadences.enumerated() {
            cadenceControl.setTitle(unitTitle(of: cadence), forSegmentAt: index)
        }

        let isWeekly = draft.cadence == .weekly
        // It keeps its place: a sheet that shrinks moves its buttons away from the finger.
        weekdaysContainer.alpha = isWeekly ? 1 : 0
        weekdaysContainer.isUserInteractionEnabled = isWeekly
        weekdaysContainer.accessibilityElementsHidden = isWeekly == false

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

        nextDateLabel.text = TaskAttributeFormatter.nextOccurrenceLine(for: draft, settledDayKey: settledDayKey)
        TaskAttributeSheetPresenter.updatePreferredSize(of: self, fitting: stack, minimumHeight: 260)
    }

    override func save() {
        var result = draft.normalized()
        result.isEnabled = true
        onSelect(result)
    }
}
