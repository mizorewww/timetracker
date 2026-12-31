import SnapKit
import UIKit

/// Shared horizontal row of ≥44pt tall attribute chips (Start Day, Due Date,
/// Reminder, Repeat, Estimate, Quantity) used by the new task card, project
/// page header, and task rows.
final class TaskAttributeChipsView: UIView {
    private static let estimatePresetMinutes = [15, 30, 45, 60, 120]

    weak var presenter: UIViewController?
    var onChange: ((TaskAttributeValues) -> Void)?
    var onToggleSkip: ((TaskOccurrenceSkip) -> Void)?
    /// What else a page can hold, offered by a chip of its own before the others.
    var addActions: [RowAction] = [] {
        didSet {
            addButton.menu = RowAction.menu(addActions)
            addButton.hide(when: addActions.isEmpty)
        }
    }

    /// Opens the page of the task, for a row that is written in place.
    var onOpen: (() -> Void)? {
        didSet { openButton.hide(when: onOpen == nil) }
    }

    private let rows = UIStackView()
    private let scrollView = ChipRowView()
    private var stack: UIStackView { scrollView.stack }

    private let openButton = UIButton(configuration: .tinted())
    private let addButton = UIButton(configuration: .tinted())
    private let startButton = UIButton(configuration: .tinted())
    private let dueButton = UIButton(configuration: .tinted())
    private let remindButton = UIButton(configuration: .tinted())
    /// While a reminder cannot ring. It opens the system's settings.
    private let silencedButton = UIButton(configuration: .tinted())
    private let repeatButton = UIButton(configuration: .tinted())
    private let estimateButton = UIButton(configuration: .tinted())
    private let quantityButton = UIButton(configuration: .tinted())
    private let conflictLabel = warningLabel("task.attr.start.afterDue")
    private let missedLabel = warningLabel("task.attr.remind.past")
    /// Below the chips, where a warning needs no scrolling.
    private let warnings = UIStackView()

    private var values = TaskAttributeValues()
    private var context = TaskAttributeContext()
    /// What was set when the page opened, which decides the order until it opens again: a chip
    /// that moved away while in use would leave another one under the finger.
    private var valuesWhenOpened: TaskAttributeValues?
    private var areNotificationsDenied = false

    var contentInsets: NSDirectionalEdgeInsets = .init(top: 0, leading: 16, bottom: 0, trailing: 16) {
        didSet { updateInsets() }
    }

    /// On a page without cards the row scrolls through the page's margins.
    override var preservesSuperviewLayoutMargins: Bool {
        didSet { updateInsets() }
    }

    override func layoutMarginsDidChange() {
        super.layoutMarginsDidChange()
        updateInsets()
    }

    private func updateInsets() {
        rows.preservesSuperviewLayoutMargins = preservesSuperviewLayoutMargins
        scrollView.preservesSuperviewLayoutMargins = preservesSuperviewLayoutMargins
        scrollView.chipInsets = contentInsets
        scrollView.chipInsets.bottom = 0
        rows.snp.updateConstraints { $0.bottom.equalToSuperview().inset(contentInsets.bottom) }
        warnings.directionalLayoutMargins = .init(top: 6, leading: scrollView.resolvedInsets.leading, bottom: 6, trailing: 16)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        scrollView.alwaysBounceHorizontal = true
        for view in [scrollView, warnings] { rows.addArrangedSubview(view) }
        rows.axis = .vertical
        rows.pin(to: self)

        stack.alignment = .center

        let menuButtons = [addButton, startButton, dueButton, remindButton, repeatButton, estimateButton]
        for button in menuButtons {
            configureBaseChip(button)
            button.showsMenuAsPrimaryAction = true
            stack.addArrangedSubview(button)
        }
        addButton.hide(when: true)
        configureBaseChip(openButton)
        openButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.onOpen?() }
        openButton.accessibilityIdentifier = "page.line.open"
        openButton.hide(when: true)
        configureBaseChip(quantityButton)
        quantityButton.addAction(UIAction { [weak self] _ in
            self?.presentQuantityEditor()
        }, for: .primaryActionTriggered)
        stack.addArrangedSubview(quantityButton)
        configureBaseChip(silencedButton)
        silencedButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        silencedButton.addAction(UIAction { _ in
            UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
        }, for: .primaryActionTriggered)
        warnings.axis = .vertical
        warnings.alignment = .leading
        warnings.spacing = 6
        warnings.isLayoutMarginsRelativeArrangement = true
        warnings.insetsLayoutMarginsFromSafeArea = false
        for view in [conflictLabel, missedLabel, silencedButton] { warnings.addArrangedSubview(view) }
        updateInsets()
        // Also the answer to the system's question brings the app back here.
        NotificationCenter.default.addObserver(
            self, selector: #selector(checkNotifications), name: UIApplication.didBecomeActiveNotification, object: nil
        )

        addButton.accessibilityIdentifier = "task.attr.add"
        startButton.accessibilityIdentifier = "task.attr.start"
        dueButton.accessibilityIdentifier = "task.attr.due"
        remindButton.accessibilityIdentifier = "task.attr.remind"
        silencedButton.accessibilityIdentifier = "task.attr.remind.silenced"
        repeatButton.accessibilityIdentifier = "task.attr.repeat"
        estimateButton.accessibilityIdentifier = "task.attr.estimate"
        quantityButton.accessibilityIdentifier = "task.attr.quantity"

        startButton.menu = UIMenu(title: AppStrings.localized("task.attr.start"), children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.startMenuElements() ?? [])
        }])
        dueButton.menu = UIMenu(title: AppStrings.localized("task.attr.due"), children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.dueMenuElements() ?? [])
        }])
        remindButton.menu = UIMenu(title: AppStrings.localized("task.attr.remind"), children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.remindMenuElements() ?? [])
        }])
        repeatButton.menu = UIMenu(title: AppStrings.localized("task.attr.repeat"), children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.repeatMenuElements() ?? [])
        }])
        estimateButton.menu = UIMenu(title: AppStrings.localized("task.attr.estimate"), children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.estimateMenuElements() ?? [])
        }])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.refreshAppearance()
        }
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// A view that stays with one task may leave out `opened` and keeps its first values.
    func configure(
        values: TaskAttributeValues, context: TaskAttributeContext = .init(), whenOpened opened: TaskAttributeValues? = nil
    ) {
        let opened = opened ?? valuesWhenOpened ?? values
        guard opened != valuesWhenOpened || self.values != values || self.context != context else { return }
        valuesWhenOpened = opened
        self.values = values
        self.context = context
        refreshAppearance()
        checkNotifications()
    }

    func configure(draft: TaskEditorDraft, store: TimeTrackerStore? = nil) {
        let context = store.map { TaskAttributeContext(draft: draft, store: $0) } ?? TaskAttributeContext()
        configure(values: TaskAttributeValues(draft: draft), context: context)
    }

    /// Saves `values` to an existing task through `SceneContext.saveTask`.
    @discardableResult
    static func save(
        values: TaskAttributeValues,
        forTaskID taskID: UUID,
        in sceneContext: SceneContext,
        name: String,
        toastIn host: UIViewController? = nil,
        avoiding usedView: UIView? = nil,
        toastMessage: String? = nil
    ) -> Bool {
        guard let task = sceneContext.store.task(for: taskID) else { return false }
        let stored = sceneContext.store.editorDraft(for: task)
        var draft = stored
        values.applying(to: &draft)
        return sceneContext.saveTask(
            draft,
            from: stored,
            name: name,
            toastIn: host,
            avoiding: usedView,
            toastMessage: toastMessage
        )
    }

    // MARK: - Appearance

    private func configureBaseChip(_ button: UIButton) {
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
    }

    /// A button only for its layout: a label on glass loses the color of its symbol.
    private static func warningLabel(_ key: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        configuration.image = UIImage(systemName: "exclamationmark.triangle.fill")
        configuration.preferredSymbolConfigurationForImage = .init(textStyle: .caption1)
        configuration.imageColorTransformer = .init { _ in Theme.conflict }
        configuration.imagePadding = 4
        configuration.title = AppStrings.localized(key)
        configuration.titleTextAttributesTransformer = .init { incoming in
            var attributes = incoming
            attributes.font = .preferredFont(forTextStyle: .subheadline)
            return attributes
        }
        configuration.baseForegroundColor = .secondaryLabel
        let label = UIButton(configuration: configuration)
        label.isUserInteractionEnabled = false
        label.accessibilityTraits = .staticText
        label.accessibilityIdentifier = key
        return label
    }

    static func styleChip(
        _ button: UIButton,
        symbol: String,
        shortName: String,
        valueText: String?,
        isOverdue: Bool = false,
        isEnabled: Bool = true
    ) {
        var config = UIButton.Configuration.tinted()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 6
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .small)
        config.title = valueText ?? shortName
        config.titleLineBreakMode = .byClipping
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = Theme.font(.subheadline, weight: valueText != nil ? .medium : .regular)
            return attributes
        }
        if isOverdue {
            config.baseForegroundColor = .systemRed
            config.baseBackgroundColor = .systemRed
        } else if valueText != nil {
            config.baseForegroundColor = UIColor(resource: .accent)
            config.baseBackgroundColor = UIColor(resource: .accent)
        } else {
            // Gray on gray would look as if it could not be tapped.
            config.baseForegroundColor = .label
            config.baseBackgroundColor = .systemGray
        }
        button.configuration = config
        button.isEnabled = isEnabled
        button.accessibilityLabel = shortName
        button.accessibilityValue = valueText ?? AppStrings.localized("editor.task.notSet")
    }

    private func refreshAppearance() {
        let now = Date()
        Self.styleChip(addButton, symbol: "plus", shortName: AppStrings.localized("tasks.add"), valueText: nil)
        addButton.accessibilityValue = nil
        Self.styleChip(
            openButton, symbol: "arrow.up.forward.square", shortName: AppStrings.localized("page.chip.open"), valueText: nil
        )
        openButton.accessibilityValue = nil

        let startText = TaskAttributeFormatter.startDayText(dayKey: values.startDayKey, now: now)
        Self.styleChip(
            startButton,
            symbol: "calendar",
            shortName: AppStrings.localized("task.attr.start"),
            valueText: startText
        )

        let dueText = values.dueAt.map { TaskAttributeFormatter.dueText(date: $0, now: now) }
        let isOverdue = values.dueAt.map { TaskAttributeFormatter.isDueOverdue($0, now: now) } ?? false
        Self.styleChip(
            dueButton,
            symbol: "flag",
            shortName: AppStrings.localized("task.attr.due"),
            valueText: dueText,
            isOverdue: isOverdue
        )

        let remindText = values.remindAt.map { TaskAttributeFormatter.remindText(date: $0, now: now) }
        Self.styleChip(
            remindButton,
            symbol: "bell",
            shortName: AppStrings.localized("task.attr.remind"),
            valueText: remindText
        )

        Self.styleChip(
            silencedButton,
            symbol: "bell.slash",
            shortName: AppStrings.localized("task.attr.remind.silenced"),
            valueText: nil
        )
        silencedButton.configuration?.titleLineBreakMode = .byWordWrapping
        silencedButton.configuration?.baseForegroundColor = Theme.conflict
        silencedButton.configuration?.baseBackgroundColor = .systemOrange
        silencedButton.accessibilityValue = nil
        let isMissed = values.remindAt.map { $0 <= now } ?? false
        let startsAfterDue = if let start = values.startDayKey, let dueAt = values.dueAt {
            start > TaskRecurrenceDayKey.value(for: dueAt, timeZone: .autoupdatingCurrent)
        } else {
            false
        }
        let shown = [
            (conflictLabel, startsAfterDue), (missedLabel, isMissed),
            (silencedButton, values.remindAt != nil && isMissed == false && areNotificationsDenied),
        ]
        if shown.contains(where: { $0.isHidden == $1 }) {
            for (view, isShown) in shown { view.hide(when: isShown == false) }
            warnings.hide(when: shown.contains(where: \.1) == false)
            // The system answers after the list has measured the row.
            invalidateCellSize()
        }

        repeatButton.hide(when: context.isGeneratedRecurrence)
        let repeatText = TaskAttributeFormatter.recurrenceText(draft: values.recurrence)
        let repeatEnabled = !(context.isRecurrenceBlockedByActiveWork && values.activeRecurrence == nil)
        Self.styleChip(
            repeatButton,
            symbol: "repeat",
            shortName: AppStrings.localized("task.attr.repeat"),
            valueText: repeatText,
            isEnabled: repeatEnabled
        )

        let estimateText = TaskAttributeFormatter.estimateText(minutes: values.estimatedMinutes)
        Self.styleChip(
            estimateButton,
            symbol: "hourglass",
            shortName: AppStrings.localized("task.attr.estimate"),
            valueText: estimateText
        )

        let quantityText = values.quantityGoal.map {
            TaskAttributeFormatter.quantityText(goal: $0, totalAmount: context.quantityTotalAmount)
        }
        Self.styleChip(
            quantityButton,
            symbol: "number",
            shortName: AppStrings.localized("task.attr.quantity"),
            valueText: quantityText,
            isEnabled: context.isQuantityIncomplete == false
        )
        placeSetChipsFirst()
    }

    /// What a task has is in view without scrolling.
    private func placeSetChipsFirst() {
        let opened = valuesWhenOpened ?? values
        let chips: [(button: UIButton, isSet: Bool)] = [
            (startButton, opened.startDayKey != nil), (dueButton, opened.dueAt != nil),
            (remindButton, opened.remindAt != nil), (repeatButton, opened.activeRecurrence != nil),
            (estimateButton, opened.estimatedMinutes != nil), (quantityButton, opened.quantityGoal != nil),
        ]
        let order = [openButton, addButton] + chips.filter(\.isSet).map(\.button) + chips.filter { $0.isSet == false }.map(\.button)
        guard stack.arrangedSubviews != order else { return }
        stack.setArranged(order)
        scrollView.contentOffset = .zero
    }

    @objc private func checkNotifications() {
        guard values.remindAt != nil else { return }
        Task { [weak self] in
            let isDenied = await NotificationAuthorization.isDenied
            guard let self, areNotificationsDenied != isDenied else { return }
            areNotificationsDenied = isDenied
            refreshAppearance()
        }
    }

    private func updateValues(_ mutate: (inout TaskAttributeValues) -> Void) {
        var next = values
        mutate(&next)
        guard next != values else { return }
        let chips = [startButton, dueButton, remindButton, repeatButton, estimateButton, quantityButton]
        let shown = chips.map(\.accessibilityValue)
        values = next
        refreshAppearance()
        if let changed = zip(chips, shown).first(where: { $0.accessibilityValue != $1 })?.0 {
            layoutIfNeeded()
            scrollView.scrollRectToVisible(
                scrollView.convert(changed.bounds, from: changed).insetBy(dx: -16, dy: 0), animated: true
            )
        }
        checkNotifications()
        onChange?(next)
    }

    // MARK: - Start Day Menu

    private func setStartDayKey(_ startDayKey: String?) {
        updateValues { next in
            next.startDayKey = startDayKey
            guard var recurrence = next.recurrence, recurrence.isEnabled else { return }
            let newAnchorKey = startDayKey ?? TaskAttributeFormatter.todayDayKey()
            if recurrence.cadence == .weekly,
               let oldDate = TaskRecurrenceDayKey.date(from: recurrence.startDayKey, timeZone: .autoupdatingCurrent),
               let newDate = TaskRecurrenceDayKey.date(from: newAnchorKey, timeZone: .autoupdatingCurrent)
            {
                let calendar = Calendar.current
                let oldBit = 1 << max(0, min(6, calendar.component(.weekday, from: oldDate) - 1))
                if recurrence.weekdayMask == oldBit {
                    let newBit = 1 << max(0, min(6, calendar.component(.weekday, from: newDate) - 1))
                    recurrence.weekdayMask = newBit
                }
            }
            recurrence.startDayKey = newAnchorKey
            next.recurrence = recurrence
        }
    }

    private func startMenuElements() -> [UIMenuElement] {
        let now = Date()
        let todayKey = TaskAttributeFormatter.todayDayKey(now: now)
        let tomorrowKey = TaskAttributeFormatter.tomorrowDayKey(now: now)
        let nextMondayKey = TaskAttributeFormatter.nextMondayDayKey(now: now)

        var items: [UIMenuElement] = [
            UIAction(
                title: AppStrings.localized("task.attr.today"),
                image: UIImage(systemName: "sun.max"),
                state: values.startDayKey == todayKey ? .on : .off
            ) { [weak self] _ in
                self?.setStartDayKey(todayKey)
            },
            UIAction(
                title: AppStrings.localized("task.attr.tomorrow"),
                image: UIImage(systemName: "sunrise"),
                state: values.startDayKey == tomorrowKey ? .on : .off
            ) { [weak self] _ in
                self?.setStartDayKey(tomorrowKey)
            },
            UIAction(
                title: AppStrings.localized("task.attr.nextMonday"),
                image: UIImage(systemName: "calendar"),
                state: values.startDayKey == nextMondayKey ? .on : .off
            ) { [weak self] _ in
                self?.setStartDayKey(nextMondayKey)
            },
            UIAction(
                title: AppStrings.localized("task.attr.chooseDate"),
                image: UIImage(systemName: "calendar.badge.plus")
            ) { [weak self] _ in
                self?.presentStartDayPicker()
            },
        ]

        if values.startDayKey != nil {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: AppStrings.localized("task.attr.clear"),
                    image: UIImage(systemName: "xmark"),
                    attributes: .destructive
                ) { [weak self] _ in
                    self?.setStartDayKey(nil)
                },
            ]))
        }
        return items
    }

    private func presentStartDayPicker() {
        guard let presenter else { return }
        let initial = values.startDayKey.flatMap { TaskRecurrenceDayKey.date(from: $0, timeZone: .autoupdatingCurrent) }
        let picker = TaskDateAttributePickerViewController(
            title: AppStrings.localized("task.attr.start"),
            initialDate: initial
        ) { [weak self] date in
            let key = TaskRecurrenceDayKey.value(for: date, timeZone: .autoupdatingCurrent)
            self?.setStartDayKey(key)
        }
        TaskAttributeSheetPresenter.present(picker, from: presenter)
    }

    // MARK: - Due Date Menu

    private func dueMenuElements() -> [UIMenuElement] {
        let now = Date()
        let calendar = Calendar.current
        let days = [
            ("task.attr.today", "sun.max", now),
            ("task.attr.tomorrow", "sunrise", calendar.date(byAdding: .day, value: 1, to: now) ?? now),
            ("task.attr.nextMonday", "calendar", TaskAttributeFormatter.nextMondayDate(now: now, calendar: calendar)),
        ]

        var items: [UIMenuElement] = days.map { key, symbol, day in
            UIAction(
                title: AppStrings.localized(key),
                image: UIImage(systemName: symbol),
                state: values.dueAt.map { calendar.isDate($0, inSameDayAs: day) } == true ? .on : .off
            ) { [weak self] _ in
                self?.updateValues { $0.dueAt = TaskAttributeFormatter.dueDate(on: day, keepingTimeOf: $0.dueAt) }
            }
        }
        items += [
            UIAction(
                title: AppStrings.localized("task.attr.chooseDate"),
                image: UIImage(systemName: "calendar.badge.plus")
            ) { [weak self] _ in
                self?.presentDueDatePicker(isTimeOn: false)
            },
            UIAction(
                title: AppStrings.localized("task.attr.due.chooseTime"),
                image: UIImage(systemName: "clock")
            ) { [weak self] _ in
                self?.presentDueDatePicker(isTimeOn: true)
            },
        ]

        if values.dueAt != nil {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: AppStrings.localized("task.attr.clear"),
                    image: UIImage(systemName: "xmark"),
                    attributes: .destructive
                ) { [weak self] _ in
                    self?.updateValues { $0.dueAt = nil }
                },
            ]))
        }
        return items
    }

    private func presentDueDatePicker(isTimeOn: Bool) {
        guard let presenter else { return }
        let picker = TaskDateAttributePickerViewController(
            title: AppStrings.localized("task.attr.due"),
            initialDate: values.dueAt,
            time: .optional(isOn: isTimeOn)
        ) { [weak self] date in
            self?.updateValues { $0.dueAt = date }
        }
        TaskAttributeSheetPresenter.present(picker, from: presenter)
    }

    // MARK: - Reminder Menu

    private func remindMenuElements() -> [UIMenuElement] {
        let now = Date()
        let calendar = Calendar.current
        let laterToday = TaskAttributeFormatter.laterTodayReminderDate(now: now, calendar: calendar)
        let tomorrowMorning = TaskAttributeFormatter.tomorrowMorningReminderDate(now: now, calendar: calendar)

        var items: [UIMenuElement] = []
        // Late in the evening it would be tomorrow.
        if calendar.isDate(laterToday, inSameDayAs: now) {
            items.append(UIAction(
                title: AppStrings.localized("task.attr.remind.laterToday"),
                subtitle: TimeDisplayFormatter.hourMinute(laterToday, calendar: calendar),
                image: UIImage(systemName: "clock")
            ) { [weak self] _ in
                self?.updateValues { $0.remindAt = laterToday }
            })
        }
        items += [
            UIAction(
                title: AppStrings.localized("task.attr.remind.tomorrowMorning"),
                subtitle: TimeDisplayFormatter.hourMinute(tomorrowMorning, calendar: calendar),
                image: UIImage(systemName: "sunrise")
            ) { [weak self] _ in
                self?.updateValues { $0.remindAt = tomorrowMorning }
            },
            UIAction(
                title: AppStrings.localized("task.attr.remind.chooseTime"),
                image: UIImage(systemName: "calendar.badge.clock")
            ) { [weak self] _ in
                self?.presentReminderPicker()
            },
        ]

        if values.remindAt != nil {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: AppStrings.localized("task.attr.clear"),
                    image: UIImage(systemName: "xmark"),
                    attributes: .destructive
                ) { [weak self] _ in
                    self?.updateValues { $0.remindAt = nil }
                },
            ]))
        }
        return items
    }

    private func presentReminderPicker() {
        guard let presenter else { return }
        let picker = TaskDateAttributePickerViewController(
            title: AppStrings.localized("task.attr.remind.pickTitle"),
            initialDate: values.remindAt ?? TaskAttributeFormatter.laterTodayReminderDate(),
            time: .required
        ) { [weak self] date in
            self?.updateValues { $0.remindAt = date }
        }
        TaskAttributeSheetPresenter.present(picker, from: presenter)
    }

    // MARK: - Recurrence Menu

    private func recurrenceAnchorDate(now: Date = Date()) -> Date {
        values.startDayKey.flatMap { TaskRecurrenceDayKey.date(from: $0, timeZone: .autoupdatingCurrent) } ?? now
    }

    private func repeatMenuElements() -> [UIMenuElement] {
        let anchor = recurrenceAnchorDate()
        let calendar = Calendar.current
        let weekdayIndex = max(0, min(6, calendar.component(.weekday, from: anchor) - 1))
        let weekdayMask = 1 << weekdayIndex

        let dailyDraft = TaskRecurrenceDraft(cadence: .daily, interval: 1, weekdayMask: 0, startingAt: anchor)
        let weekdaysDraft = TaskRecurrenceDraft(
            cadence: .weekly, interval: 1, weekdayMask: TaskRecurrenceDraft.weekdaysMask, startingAt: anchor
        )
        let weeklyDraft = TaskRecurrenceDraft(
            cadence: .weekly, interval: 1, weekdayMask: weekdayMask, startingAt: anchor
        )
        let monthlyDraft = TaskRecurrenceDraft(cadence: .monthly, interval: 1, weekdayMask: 0, startingAt: anchor)

        let active = values.activeRecurrence?.normalized()
        let isDaily = active?.cadence == .daily && active?.interval == 1
        let isWeekdays = active?.cadence == .weekly && active?.interval == 1
            && active?.weekdayMask == TaskRecurrenceDraft.weekdaysMask
        let isThisWeekly = active?.cadence == .weekly && active?.interval == 1
            && (active?.weekdayMask == weekdayMask || active?.weekdayMask == 0)
        let isMonthly = active?.cadence == .monthly && active?.interval == 1

        let presets = [
            (dailyDraft, isDaily), (weekdaysDraft, isWeekdays), (weeklyDraft, isThisWeekly), (monthlyDraft, isMonthly),
        ]
        let nextLine = values.activeRecurrence.flatMap {
            TaskAttributeFormatter.nextOccurrenceLine(for: $0, settledDayKey: context.settledDayKey)
        }
        let isCustom = active != nil && presets.contains(where: \.1) == false

        var items: [UIMenuElement] = [UIAction(
            title: AppStrings.localized("task.attr.repeat.none"),
            state: active == nil ? .on : .off
        ) { [weak self] _ in
            self?.updateValues { $0.recurrence = nil }
        }]
        items += presets.map { draft, isOn in
            UIAction(
                title: draft.summaryText() ?? AppStrings.localized("task.attr.repeat"),
                subtitle: isOn ? nextLine : nil,
                state: isOn ? .on : .off
            ) { [weak self] _ in
                self?.updateValues { $0.recurrence = draft }
            }
        }
        items.append(UIAction(
            title: AppStrings.localized("task.attr.repeat.custom"),
            subtitle: isCustom ? nextLine : nil,
            image: UIImage(systemName: "slider.horizontal.3"),
            state: isCustom ? .on : .off
        ) { [weak self] _ in
            self?.presentCustomRecurrence()
        })

        if let skip = context.skip {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: skip.actionTitle,
                    image: UIImage(systemName: skip.actionSymbol)
                ) { [weak self] _ in
                    self?.onToggleSkip?(skip)
                },
            ]))
        }
        return items
    }

    private func presentCustomRecurrence() {
        guard let presenter else { return }
        let picker = CustomRecurrenceViewController(
            initial: values.activeRecurrence,
            anchorDate: recurrenceAnchorDate(),
            settledDayKey: context.settledDayKey
        ) { [weak self] next in
            self?.updateValues { $0.recurrence = next }
        }
        TaskAttributeSheetPresenter.present(picker, from: presenter)
    }

    // MARK: - Estimate Menu

    private func estimateMenuElements() -> [UIMenuElement] {
        var items: [UIMenuElement] = Self.estimatePresetMinutes.map { minutes in
            UIAction(
                title: TaskAttributeFormatter.estimateText(minutes: minutes) ?? "\(minutes)",
                state: values.estimatedMinutes == minutes ? .on : .off
            ) { [weak self] _ in
                self?.updateValues { $0.estimatedMinutes = minutes }
            }
        }
        let isCustom = values.estimatedMinutes.map { Self.estimatePresetMinutes.contains($0) == false } ?? false
        items.append(UIAction(
            title: AppStrings.localized("task.attr.estimate.other"),
            image: UIImage(systemName: "clock"),
            state: isCustom ? .on : .off
        ) { [weak self] _ in
            self?.presentDurationPicker()
        })

        if values.estimatedMinutes != nil {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: AppStrings.localized("task.attr.clear"),
                    image: UIImage(systemName: "xmark"),
                    attributes: .destructive
                ) { [weak self] _ in
                    self?.updateValues { $0.estimatedMinutes = nil }
                },
            ]))
        }
        return items
    }

    private func presentDurationPicker() {
        guard let presenter else { return }
        let picker = TaskDurationPickerViewController(initialMinutes: values.estimatedMinutes) { [weak self] minutes in
            self?.updateValues { $0.estimatedMinutes = minutes }
        }
        TaskAttributeSheetPresenter.present(picker, from: presenter)
    }

    // MARK: - Quantity Goal Alert

    private func presentQuantityEditor() {
        guard let presenter, context.isQuantityIncomplete == false else { return }
        let existing = values.quantityGoal
        let hasProgress = context.hasQuantityProgress

        let explanation = AppStrings.localized(
            hasProgress ? "task.quantity.editor.unitLockedFooter" : "task.quantity.editor.footer"
        )
        let alert = UIAlertController(
            title: AppStrings.localized("task.quantity.editor.section"), message: explanation, preferredStyle: .alert
        )

        var targetFieldRef: UITextField?
        var unitFieldRef: UITextField?

        let saveAction = UIAlertAction(title: AppStrings.save, style: .default) { [weak self] _ in
            guard let self else { return }
            let rawTarget = targetFieldRef?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let targetAmount = Int(rawTarget) ?? 0
            let unit = hasProgress
                ? (existing?.unitLabel ?? "")
                : UserText.singleLine(unitFieldRef?.text ?? "")
            let candidate = TaskQuantityGoalDraft(targetAmount: targetAmount, unitLabel: unit)
            guard TaskProgressDraftPersistencePolicy.quantityValidationError(for: candidate) == nil else { return }
            updateValues { $0.quantityGoal = candidate }
        }

        let validate: () -> Void = { [weak alert] in
            let rawTarget = targetFieldRef?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let targetAmount = Int(rawTarget) ?? 0
            let unit = hasProgress
                ? (existing?.unitLabel ?? "")
                : UserText.singleLine(unitFieldRef?.text ?? "")
            let candidate = TaskQuantityGoalDraft(targetAmount: targetAmount, unitLabel: unit)
            let error = TaskProgressDraftPersistencePolicy.quantityValidationError(for: candidate)
            saveAction.isEnabled = error == nil
            alert?.message = rawTarget.isEmpty && unit.isEmpty ? explanation : error?.localizedDescription ?? explanation
        }

        alert.addTextField { field in
            targetFieldRef = field
            field.keyboardType = .numberPad
            field.placeholder = AppStrings.localized("task.quantity.editor.target")
            field.text = existing.map { "\($0.targetAmount)" } ?? ""
            field.clearButtonMode = .whileEditing
            field.addAction(UIAction { _ in validate() }, for: .editingChanged)
        }
        alert.addTextField { field in
            unitFieldRef = field
            field.placeholder = AppStrings.localized("task.quantity.editor.unit")
            field.text = existing?.unitLabel ?? ""
            field.isEnabled = hasProgress == false
            if hasProgress {
                field.textColor = .secondaryLabel
            } else {
                field.clearButtonMode = .whileEditing
                field.addAction(UIAction { _ in validate() }, for: .editingChanged)
            }
        }

        validate()
        alert.addAction(saveAction)

        if existing != nil {
            alert.addAction(UIAlertAction(
                title: AppStrings.localized("task.attr.clear"),
                style: .destructive
            ) { [weak self, weak presenter] _ in
                guard let self else { return }
                if hasProgress == false {
                    updateValues { $0.quantityGoal = nil }
                } else {
                    presenter?.confirm(
                        title: AppStrings.localized("task.quantity.editor.remove.title"),
                        message: AppStrings.localized("task.quantity.editor.remove.message"),
                        actionTitle: AppStrings.localized("task.quantity.editor.remove.confirm")
                    ) { [weak self] in
                        self?.updateValues { $0.quantityGoal = nil }
                    }
                }
            })
        }

        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        presenter.topmostPresented.present(alert, animated: true)
    }
}
