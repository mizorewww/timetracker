import Foundation

/// The editable attribute fields shown by `TaskAttributeChipsView`.
nonisolated struct TaskAttributeValues: Equatable, Sendable {
    var startDayKey: String?
    var dueAt: Date?
    var remindAt: Date?
    var recurrence: TaskRecurrenceDraft?
    var estimatedMinutes: Int?
    var quantityGoal: TaskQuantityGoalDraft?

    init(
        startDayKey: String? = nil,
        dueAt: Date? = nil,
        remindAt: Date? = nil,
        recurrence: TaskRecurrenceDraft? = nil,
        estimatedMinutes: Int? = nil,
        quantityGoal: TaskQuantityGoalDraft? = nil
    ) {
        self.startDayKey = startDayKey
        self.dueAt = dueAt
        self.remindAt = remindAt
        self.recurrence = recurrence
        self.estimatedMinutes = estimatedMinutes
        self.quantityGoal = quantityGoal
    }

    init(draft: TaskEditorDraft) {
        startDayKey = draft.startDayKey
        dueAt = draft.dueAt
        remindAt = draft.remindAt
        recurrence = draft.recurrence
        estimatedMinutes = draft.estimatedMinutes
        quantityGoal = draft.quantityGoal
    }

    func applying(to draft: inout TaskEditorDraft) {
        draft.startDayKey = startDayKey
        draft.dueAt = dueAt
        draft.remindAt = remindAt
        draft.recurrence = recurrence
        draft.estimatedMinutes = estimatedMinutes
        draft.quantityGoal = quantityGoal
    }

    var activeRecurrence: TaskRecurrenceDraft? {
        guard let recurrence, recurrence.isEnabled else { return nil }
        return recurrence
    }
}

/// Read-only context needed by `TaskAttributeChipsView` to enforce quantity
/// unit-locking, removal confirmation, recurrence eligibility and "Skip this
/// occurrence".
nonisolated struct TaskAttributeContext: Equatable, Sendable {
    var quantityTotalAmount: Int64 = 0
    var hasQuantityProgress = false
    var isQuantityIncomplete = false
    var isGeneratedRecurrence = false
    var isRecurrenceBlockedByActiveWork = false
    /// Set only when the template has an uncompleted, non-skipped latest
    /// occurrence.
    var skippableOccurrenceTaskID: UUID?

    init(
        quantityTotalAmount: Int64 = 0,
        hasQuantityProgress: Bool = false,
        isQuantityIncomplete: Bool = false,
        isGeneratedRecurrence: Bool = false,
        isRecurrenceBlockedByActiveWork: Bool = false,
        skippableOccurrenceTaskID: UUID? = nil
    ) {
        self.quantityTotalAmount = quantityTotalAmount
        self.hasQuantityProgress = hasQuantityProgress
        self.isQuantityIncomplete = isQuantityIncomplete
        self.isGeneratedRecurrence = isGeneratedRecurrence
        self.isRecurrenceBlockedByActiveWork = isRecurrenceBlockedByActiveWork
        self.skippableOccurrenceTaskID = skippableOccurrenceTaskID
    }

    @MainActor
    init(draft: TaskEditorDraft, store: TimeTrackerStore) {
        guard let taskID = draft.taskID else {
            self.init()
            return
        }
        let quantityState = store.taskQuantityProgressReadState(for: taskID)
        var total: Int64 = 0
        var hasProgress = false
        var isIncomplete = false
        switch quantityState {
        case .none:
            break
        case .incomplete:
            isIncomplete = true
        case let .available(snapshot):
            total = snapshot.totalAmount
            hasProgress = snapshot.entryCount > 0
        }

        let isGenerated = store.isGeneratedRecurrenceTask(taskID: taskID)
        let summary = store.recurrenceSummary(forTemplateTaskID: taskID)
        let isRecurrenceBlocked = summary == nil && store.taskHasActiveWork(taskID: taskID)
        let skippableID: UUID? = if let summary,
                                    summary.isEnabled,
                                    summary.isLatestOccurrenceSkipped == false,
                                    let latestID = summary.latestOccurrenceTaskID,
                                    let latestTask = store.task(for: latestID),
                                    latestTask.isCompleted == false
        {
            latestID
        } else {
            nil
        }

        self.init(
            quantityTotalAmount: total,
            hasQuantityProgress: hasProgress,
            isQuantityIncomplete: isIncomplete,
            isGeneratedRecurrence: isGenerated,
            isRecurrenceBlockedByActiveWork: isRecurrenceBlocked,
            skippableOccurrenceTaskID: skippableID
        )
    }
}

/// Shared date math and concise localized text formatting for both attribute
/// chips and inline gray task metadata.
nonisolated enum TaskAttributeFormatter {
    // MARK: - Date presets & predicates

    static func todayDayKey(
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        TaskRecurrenceDayKey.value(for: now, timeZone: timeZone)
    }

    static func tomorrowDayKey(
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        return TaskRecurrenceDayKey.value(for: tomorrow, timeZone: calendar.timeZone)
    }

    /// The next Monday strictly after `now`'s calendar day.
    static func nextMondayDate(
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        let startOfToday = calendar.startOfDay(for: now)
        return calendar.nextDate(
            after: startOfToday,
            matching: DateComponents(weekday: 2),
            matchingPolicy: .nextTime
        ) ?? calendar.date(byAdding: .day, value: 7, to: startOfToday) ?? startOfToday
    }

    static func nextMondayDayKey(
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        TaskRecurrenceDayKey.value(
            for: nextMondayDate(now: now, calendar: calendar),
            timeZone: calendar.timeZone
        )
    }

    /// Date-only due dates are stored at 23:59:00 local time (matching `tt`).
    static func dateOnlyDueDate(
        for date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(bySettingHour: 23, minute: 59, second: 0, of: start) ?? start
    }

    static func hasExplicitDueTime(
        _ dueAt: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Bool {
        let components = calendar.dateComponents([.hour, .minute], from: dueAt)
        return !(components.hour == 23 && components.minute == 59)
    }

    static func isDueOverdue(
        _ dueAt: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> Bool {
        if hasExplicitDueTime(dueAt, calendar: calendar) {
            return dueAt < now
        }
        return calendar.startOfDay(for: dueAt) < calendar.startOfDay(for: now)
    }

    /// Next whole hour + 1 hour (e.g. 14:23 -> 16:00).
    static func laterTodayReminderDate(
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        return calendar.date(byAdding: .hour, value: 2, to: hourStart) ?? now.addingTimeInterval(7200)
    }

    /// Tomorrow at 9:00 AM local time.
    static func tomorrowMorningReminderDate(
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        let startOfToday = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    // MARK: - Formatting

    static func shortDayLabel(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let resolvedLocale = AppStrings.resolvedLocale(for: locale)
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let offset = calendar.dateComponents([.day], from: today, to: day).day

        switch offset {
        case 0:
            return AppStrings.localized("task.attr.today", locale: locale)
        case 1:
            return AppStrings.localized("task.attr.tomorrow", locale: locale)
        case -1:
            return AppStrings.localized("task.attr.yesterday", locale: locale)
        case let value? where value >= 2 && value <= 6:
            return date.formatted(
                Date.FormatStyle(locale: resolvedLocale, calendar: calendar, timeZone: calendar.timeZone)
                    .weekday(.abbreviated)
            )
        default:
            let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: today)
            var style = Date.FormatStyle(locale: resolvedLocale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated)
                .day()
            if sameYear == false {
                style = style.year()
            }
            return date.formatted(style)
        }
    }

    static func startDayText(
        dayKey: String?,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String? {
        guard let dayKey,
              let date = TaskRecurrenceDayKey.date(from: dayKey, timeZone: calendar.timeZone)
        else { return nil }
        let label = shortDayLabel(for: date, now: now, calendar: calendar, locale: locale)
        return String(format: AppStrings.localized("task.attr.start.valueFormat", locale: locale), label)
    }

    static func dueText(
        date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let dayText = shortDayLabel(for: date, now: now, calendar: calendar, locale: locale)
        if hasExplicitDueTime(date, calendar: calendar) {
            let timeText = TimeDisplayFormatter.hourMinute(
                date,
                calendar: calendar,
                locale: AppStrings.resolvedLocale(for: locale)
            )
            return String(
                format: AppStrings.localized("task.attr.due.valueWithTimeFormat", locale: locale),
                dayText,
                timeText
            )
        }
        return String(format: AppStrings.localized("task.attr.due.valueFormat", locale: locale), dayText)
    }

    static func remindText(
        date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let resolvedLocale = AppStrings.resolvedLocale(for: locale)
        let timeText = TimeDisplayFormatter.hourMinute(date, calendar: calendar, locale: resolvedLocale)
        if calendar.isDate(date, inSameDayAs: now) {
            return String(format: AppStrings.localized("task.attr.remind.timeOnlyFormat", locale: locale), timeText)
        }
        let dayText = shortDayLabel(for: date, now: now, calendar: calendar, locale: locale)
        return String(
            format: AppStrings.localized("task.attr.remind.dayTimeFormat", locale: locale),
            dayText,
            timeText
        )
    }

    static func recurrenceText(
        draft: TaskRecurrenceDraft?,
        locale: Locale = .autoupdatingCurrent
    ) -> String? {
        guard let draft, draft.isEnabled else { return nil }
        return draft.summaryText(locale: locale)
    }

    static func estimateText(
        minutes: Int?,
        locale: Locale = .autoupdatingCurrent
    ) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        return DurationFormatter.compact(minutes * 60, locale: AppStrings.resolvedLocale(for: locale))
    }

    static func quantityText(
        goal: TaskQuantityGoalDraft,
        totalAmount: Int64 = 0,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        String.localizedStringWithFormat(
            AppStrings.localized("task.attr.quantity.valueFormat", locale: locale),
            totalAmount,
            Int64(goal.targetAmount),
            goal.unitLabel
        )
    }

    static func completedDateText(
        _ date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        shortDayLabel(for: date, now: now, calendar: calendar, locale: locale)
    }

    static func nextOccurrenceLine(
        for draft: TaskRecurrenceDraft,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String? {
        guard let schedule = TaskRecurrenceSchedule(draft: draft) else { return nil }
        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: schedule.timeZone)
        let referenceKey = max(todayKey, draft.startDayKey)
        guard let nextDayKey = schedule.occurrenceDayKeys(startingFrom: referenceKey).first(where: { _ in true }),
              let date = TaskRecurrenceDayKey.date(from: nextDayKey, timeZone: schedule.timeZone)
        else { return nil }
        let resolvedLocale = AppStrings.resolvedLocale(for: locale)
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        var style = Date.FormatStyle(locale: resolvedLocale, calendar: calendar, timeZone: schedule.timeZone)
            .month(.abbreviated)
            .day()
            .weekday(.abbreviated)
        if sameYear == false {
            style = style.year()
        }
        return String(
            format: AppStrings.localized("task.attr.repeat.nextDateFormat", locale: locale),
            date.formatted(style)
        )
    }
}
