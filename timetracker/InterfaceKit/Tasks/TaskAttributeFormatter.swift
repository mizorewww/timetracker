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
/// unit-locking, removal confirmation, recurrence eligibility, "Skip this
/// occurrence" and the next date.
nonisolated struct TaskAttributeContext: Equatable, Sendable {
    /// Nil for a task that is still being made.
    var taskID: UUID?
    var quantityTotalAmount: Int64 = 0
    var hasQuantityProgress = false
    var isQuantityIncomplete = false
    var isGeneratedRecurrence = false
    var isRecurrenceBlockedByActiveWork = false
    var skip: TaskOccurrenceSkip?
    /// The latest day of the repeating task when it is done or skipped.
    var settledDayKey: String?
}

@MainActor
extension TaskAttributeContext {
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
        let summary = store.recurrenceSummary(forTemplateTaskID: store.repeatingTaskID(for: taskID))
        let isRecurrenceBlocked = summary?.isEnabled != true && store.taskHasActiveWork(taskID: taskID)
        let isLatestSettled = summary.map { summary in
            summary.isLatestOccurrenceSkipped
                || summary.latestOccurrenceTaskID.flatMap(store.task)?.isCompleted == true
        } ?? false

        self.init(
            taskID: taskID,
            quantityTotalAmount: total,
            hasQuantityProgress: hasProgress,
            isQuantityIncomplete: isIncomplete,
            isGeneratedRecurrence: isGenerated,
            isRecurrenceBlockedByActiveWork: isRecurrenceBlocked,
            skip: store.task(for: taskID).flatMap(store.occurrenceSkip),
            settledDayKey: isLatestSettled ? summary?.latestOccurrenceDayKey : nil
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

    /// Another day for a deadline, at the time of day it had.
    static func dueDate(
        on day: Date,
        keepingTimeOf dueAt: Date?,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        guard let dueAt, hasExplicitDueTime(dueAt, calendar: calendar) else {
            return dateOnlyDueDate(for: day, calendar: calendar)
        }
        let time = calendar.dateComponents([.hour, .minute], from: dueAt)
        return calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day) ?? day
    }

    static func hasExplicitDueTime(
        _ dueAt: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Bool {
        let components = calendar.dateComponents([.hour, .minute], from: dueAt)
        return !(components.hour == 23 && components.minute == 59)
    }

    /// At its end, which is no time yet.
    static func currentDay(of recurrence: TaskRecurrenceDraft) -> Date? {
        guard let schedule = TaskRecurrenceSchedule(draft: recurrence) else { return nil }
        let today = TaskRecurrenceDayKey.value(for: Date(), timeZone: schedule.timeZone)
        return (schedule.latestOccurrence(onOrBefore: today) ?? schedule.occurrenceDayKeys(startingFrom: today).first { _ in true })
            .flatMap { TaskRecurrenceDayKey.date(from: $0, timeZone: schedule.timeZone) }.map { dateOnlyDueDate(for: $0) }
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

    /// "Today", and so on, as seen from `now`, a weekday within the week if it `namesWeekdays`, or the date.
    static func shortDayLabel(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        namesWeekdays: Bool = true,
        inSentence: Bool = false
    ) -> String {
        func named(_ key: String) -> String {
            let name = AppStrings.localized(key)
            return inSentence ? name.lowercased(with: AppStrings.resolvedLocale) : name
        }
        switch calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day {
        case 0: return named("task.attr.today")
        case 1: return named("task.attr.tomorrow")
        case -1: return named("task.attr.yesterday")
        case let value? where namesWeekdays && (2 ... 6).contains(value):
            return date.formatted(
                Date.FormatStyle(locale: AppStrings.resolvedLocale, calendar: calendar, timeZone: calendar.timeZone)
                    .weekday(.abbreviated)
            )
        default: return dateText(for: date, now: now, calendar: calendar)
        }
    }

    /// The date, with the year when it is not that of `now`.
    static func dateText(for date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        let style = Date.FormatStyle(locale: AppStrings.resolvedLocale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated)
            .day()
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
    }

    static func startDayText(
        dayKey: String?,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String? {
        guard let dayKey,
              let date = TaskRecurrenceDayKey.date(from: dayKey, timeZone: calendar.timeZone)
        else { return nil }
        let label = shortDayLabel(for: date, now: now, calendar: calendar)
        return String(format: AppStrings.localized("task.attr.start.valueFormat"), label)
    }

    /// On the page of another day the date is written out: "yesterday" would be read from that day.
    static func dueText(
        date: Date,
        on day: Date? = nil,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let isOtherDay = day.map { calendar.isDate($0, inSameDayAs: now) == false } ?? false
        let dayText = isOtherDay
            ? dateText(for: date, now: now, calendar: calendar)
            : shortDayLabel(for: date, now: now, calendar: calendar)
        if hasExplicitDueTime(date, calendar: calendar) {
            let timeText = TimeDisplayFormatter.hourMinute(date, calendar: calendar)
            return String(
                format: AppStrings.localized("task.attr.due.valueWithTimeFormat"),
                dayText,
                timeText
            )
        }
        return String(format: AppStrings.localized("task.attr.due.valueFormat"), dayText)
    }

    /// The places of a task on the timeline, each day named once.
    static func plannedText(
        starts: [Date],
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String? {
        guard starts.isEmpty == false else { return nil }
        let places = starts.enumerated().map { index, start in
            let time = TimeDisplayFormatter.hourMinute(start, calendar: calendar)
            if index > 0, calendar.isDate(start, inSameDayAs: starts[index - 1]) { return time }
            return shortDayLabel(for: start, now: now, calendar: calendar) + " " + time
        }
        return String(
            format: AppStrings.localized("task.attr.planned.valueFormat"),
            places.joined(separator: AppStrings.localized("common.listSeparator"))
        )
    }

    /// The time has passed: it does not ring any more.
    static func isReminderPast(_ remindAt: Date?, now: Date = Date()) -> Bool { remindAt.map { $0 <= now } ?? false }

    /// Also says so of one whose time has passed.
    static func reminderText(date: Date, now: Date = Date()) -> String {
        let text = remindText(date: date, now: now)
        return isReminderPast(date, now: now) ? "\(text) · \(AppStrings.localized("task.attr.remind.past"))" : text
    }

    static func remindText(
        date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let timeText = TimeDisplayFormatter.hourMinute(date, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) {
            return String(format: AppStrings.localized("task.attr.remind.timeOnlyFormat"), timeText)
        }
        let dayText = shortDayLabel(for: date, now: now, calendar: calendar)
        return String(
            format: AppStrings.localized("task.attr.remind.dayTimeFormat"),
            dayText,
            timeText
        )
    }

    static func recurrenceText(draft: TaskRecurrenceDraft?) -> String? {
        guard let draft, draft.isEnabled else { return nil }
        return draft.summaryText()
    }

    static func estimateText(minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        return DurationFormatter.compact(minutes * 60, locale: AppStrings.resolvedLocale)
    }

    static func quantityText(
        goal: TaskQuantityGoalDraft,
        totalAmount: Int64 = 0
    ) -> String {
        String.localizedStringWithFormat(
            AppStrings.localized("task.attr.quantity.valueFormat"),
            totalAmount,
            Int64(goal.targetAmount),
            goal.unitLabel
        )
    }

    /// The progress of the first of the tasks that counts something: a day of a repeating task before the task itself.
    @MainActor
    static func quantityText(of tasks: [TaskNode?], in store: TimeTrackerStore) -> String? {
        for case let task? in tasks {
            guard case let .available(progress) = store.taskQuantityProgressReadState(for: task.id) else { continue }
            return quantityText(
                goal: TaskQuantityGoalDraft(targetAmount: Int(progress.targetAmount), unitLabel: progress.unitLabel),
                totalAmount: progress.totalAmount
            )
        }
        return nil
    }

    /// Says that the timer is that of another day of a repeating task.
    @MainActor
    static func otherDayRunningText(of actionTask: TaskNode?, in store: TimeTrackerStore) -> String? {
        guard let actionTask, let segment = store.activeSegment(for: actionTask.id), segment.taskID != actionTask.id else { return nil }
        return runningDayText(of: segment, in: store)
    }

    /// Unless it is that of today.
    @MainActor
    static func runningDayText(of segment: TimeSegment, in store: TimeTrackerStore) -> String? {
        dayText(of: segment, in: store).map { String(format: AppStrings.localized("timer.otherDayFormat"), $0) }
    }

    /// The day of a repeating task that the record is of, unless that is today.
    @MainActor
    static func dayText(of segment: TimeSegment, in store: TimeTrackerStore) -> String? {
        store.taskRecurrenceOccurrence(ofGeneratedTask: segment.taskID).flatMap { otherDayText(dayKey: $0.occurrenceDayKey) }
    }

    private static func otherDayText(dayKey: String) -> String? {
        guard dayKey != todayDayKey() else { return nil }
        return TaskRecurrenceDayKey.date(from: dayKey, timeZone: .autoupdatingCurrent).map { shortDayLabel(for: $0, namesWeekdays: false) }
    }

    /// What a row says below its task, on one line that is cut at the end: first when it is due.
    @MainActor
    static func details(
        of task: TaskNode, actionTask: TaskNode?, due: String?, lastNote: String? = nil, parentPath: String?, in store: TimeTrackerStore
    ) -> [String?] {
        let recurrence = store.recurrenceSummary(forTemplateTaskID: store.repeatingTaskID(for: task.id))
        let running = otherDayRunningText(of: actionTask, in: store)
        return [
            due,
            running,
            lastNote.map { String(format: AppStrings.localized("page.meta.lastNoteFormat"), $0) },
            parentPath,
            running == nil && lastNote == nil && recurrence?.isEnabled == true ? recurrence?.summaryText : nil,
            actionTask.flatMap(store.occurrenceSkip).flatMap { $0.isSkipped ? skippedText(dayKey: $0.dayKey) : nil },
            quantityText(of: [actionTask, task], in: store),
        ]
    }

    /// Today is not named.
    private static func skippedText(dayKey: String) -> String {
        otherDayText(dayKey: dayKey).map { String(format: AppStrings.localized("task.recurrence.skipped.dayFormat"), $0) }
            ?? AppStrings.localized("project.occurrences.status.skipped")
    }

    static func completedDateText(
        _ date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        shortDayLabel(for: date, now: now, calendar: calendar)
    }

    static func nextOccurrenceLine(
        for draft: TaskRecurrenceDraft,
        settledDayKey: String?,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String? {
        guard let schedule = TaskRecurrenceSchedule(draft: draft) else { return nil }
        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: schedule.timeZone)
        let referenceKey = max(todayKey, draft.startDayKey)
        let settledKey = settledDayKey.flatMap { $0 >= referenceKey ? $0 : nil }
        guard let nextDayKey = settledKey.map(schedule.nextOccurrence(after:))
            ?? schedule.occurrenceDayKeys(startingFrom: referenceKey).first(where: { _ in true }),
            let date = TaskRecurrenceDayKey.date(from: nextDayKey, timeZone: schedule.timeZone)
        else { return nil }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        var style = Date.FormatStyle(locale: AppStrings.resolvedLocale, calendar: calendar, timeZone: schedule.timeZone)
            .month(.abbreviated)
            .day()
            .weekday(.abbreviated)
        if sameYear == false {
            style = style.year()
        }
        return String(
            format: AppStrings.localized("task.attr.repeat.nextDateFormat"),
            date.formatted(style)
        )
    }
}
