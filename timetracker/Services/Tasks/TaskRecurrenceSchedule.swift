import Foundation

/// Pure date schedule backed by Foundation's `Calendar.RecurrenceRule`.
///
/// Anchors every calculation at local noon (12:00) so DST transitions — even
/// midnight transitions — never shift an occurrence onto a neighboring day, and
/// uses `.previousTimePreservingSmallerComponents` so monthly day 31 lands on
/// the last day of shorter months.
nonisolated struct TaskRecurrenceSchedule: Equatable, Hashable, Sendable {
    let cadence: TaskRecurrenceCadence
    let interval: Int
    /// Weekly weekday bits from Sunday (`1 << 0`) through Saturday (`1 << 6`).
    /// Zero means the weekday of `startDayKey`.
    let weekdayMask: Int
    let startDayKey: String
    let timeZone: TimeZone

    init?(
        cadence: TaskRecurrenceCadence,
        interval: Int = 1,
        weekdayMask: Int = 0,
        startDayKey: String,
        timeZone: TimeZone
    ) {
        guard interval >= 1,
              TaskRecurrenceDayKey.isCanonical(startDayKey)
        else {
            return nil
        }
        self.cadence = cadence
        self.interval = interval
        self.weekdayMask = weekdayMask
        self.startDayKey = startDayKey
        self.timeZone = timeZone
    }

    init?(rule: TaskRecurrenceRule) {
        guard let cadence = TaskRecurrenceCadence(rawValue: rule.cadenceRaw),
              let timeZone = TimeZone(identifier: rule.timeZoneIdentifier)
        else {
            return nil
        }
        self.init(
            cadence: cadence,
            interval: rule.interval,
            weekdayMask: rule.weekdayMask,
            startDayKey: rule.startDayKey,
            timeZone: timeZone
        )
    }

    init?(draft: TaskRecurrenceDraft) {
        let normalized = draft.normalized()
        guard let timeZone = TimeZone(identifier: normalized.timeZoneIdentifier) else {
            return nil
        }
        self.init(
            cadence: normalized.cadence,
            interval: normalized.interval,
            weekdayMask: normalized.weekdayMask,
            startDayKey: normalized.startDayKey,
            timeZone: timeZone
        )
    }

    /// Most recent scheduled day on or before `dayKey`, never earlier than `startDayKey`.
    func latestOccurrence(onOrBefore dayKey: String) -> String? {
        guard dayKey >= startDayKey else { return nil }
        let calendar = makeCalendar()
        guard let anchor = noonDate(for: startDayKey, in: calendar),
              let target = noonDate(for: dayKey, in: calendar),
              let upper = calendar.date(byAdding: .day, value: 1, to: target)
        else {
            return nil
        }
        let lower = max(anchor, lookbackStart(before: target, in: calendar))
        let rule = makeRecurrenceRule(calendar: calendar)
        var latest: Date?
        for date in rule.recurrences(of: anchor, in: lower ..< upper) {
            latest = date
        }
        return latest.map { TaskRecurrenceDayKey.value(for: $0, timeZone: timeZone) }
    }

    func latestOccurrence(onOrBefore date: Date) -> String? {
        latestOccurrence(onOrBefore: TaskRecurrenceDayKey.value(for: date, timeZone: timeZone))
    }

    /// Next scheduled day strictly after `dayKey`, never earlier than `startDayKey`.
    func nextOccurrence(after dayKey: String) -> String? {
        let calendar = makeCalendar()
        guard let target = noonDate(for: dayKey, in: calendar),
              let nextDay = calendar.date(byAdding: .day, value: 1, to: target)
        else {
            return nil
        }
        let nextDayKey = TaskRecurrenceDayKey.value(for: nextDay, timeZone: timeZone)
        return occurrenceDayKeys(startingFrom: nextDayKey).first { _ in true }
    }

    func nextOccurrence(after date: Date) -> String? {
        nextOccurrence(after: TaskRecurrenceDayKey.value(for: date, timeZone: timeZone))
    }

    /// Lazy sequence of scheduled day keys on or after `max(dayKey, startDayKey)`.
    func occurrenceDayKeys(startingFrom dayKey: String) -> AnySequence<String> {
        let calendar = makeCalendar()
        guard let anchor = noonDate(for: startDayKey, in: calendar),
              let requested = noonDate(for: dayKey, in: calendar)
        else {
            return AnySequence([])
        }
        let lower = max(anchor, requested)
        let rule = makeRecurrenceRule(calendar: calendar)
        let timeZone = timeZone
        return AnySequence(
            rule.recurrences(of: anchor, in: lower ..< Date.distantFuture)
                .lazy
                .map { TaskRecurrenceDayKey.value(for: $0, timeZone: timeZone) }
        )
    }

    /// Localized human-readable description of this schedule.
    func summaryText(locale: Locale = .autoupdatingCurrent) -> String {
        switch cadence {
        case .daily:
            if interval == 1 {
                return AppStrings.localized("task.recurrence.summary.daily", locale: locale)
            }
            return String.localizedStringWithFormat(
                AppStrings.localized("task.recurrence.summary.everyNDaysFormat", locale: locale),
                Int64(interval)
            )

        case .weekly:
            let mask = effectiveWeekdayMask
            if interval == 1, mask == TaskRecurrenceDraft.weekdaysMask {
                return AppStrings.localized("task.recurrence.summary.weekdays", locale: locale)
            }
            if interval == 1, mask == TaskRecurrenceDraft.validWeekdayMaskBits {
                return AppStrings.localized("task.recurrence.summary.daily", locale: locale)
            }
            let names = formattedWeekdayNames(mask: mask, locale: locale)
            if interval == 1 {
                return String.localizedStringWithFormat(
                    AppStrings.localized("task.recurrence.summary.weeklyFormat", locale: locale),
                    names
                )
            }
            return String.localizedStringWithFormat(
                AppStrings.localized("task.recurrence.summary.everyNWeeksFormat", locale: locale),
                Int64(interval),
                names
            )

        case .monthly:
            let day = dayOfMonth
            if interval == 1 {
                return String.localizedStringWithFormat(
                    AppStrings.localized("task.recurrence.summary.monthlyDayFormat", locale: locale),
                    Int64(day)
                )
            }
            return String.localizedStringWithFormat(
                AppStrings.localized("task.recurrence.summary.everyNMonthsDayFormat", locale: locale),
                Int64(interval),
                Int64(day)
            )
        }
    }

    // MARK: - Private helpers

    private var effectiveWeekdayMask: Int {
        if weekdayMask != 0 { return weekdayMask }
        let calendar = makeCalendar()
        guard let anchor = noonDate(for: startDayKey, in: calendar) else {
            return 0
        }
        let weekdayIndex = calendar.component(.weekday, from: anchor) - 1
        return 1 << weekdayIndex
    }

    private var dayOfMonth: Int {
        let calendar = makeCalendar()
        guard let start = TaskRecurrenceDayKey.date(from: startDayKey, timeZone: timeZone) else { return 1 }
        return calendar.component(.day, from: start)
    }

    private func formattedWeekdayNames(mask: Int, locale: Locale) -> String {
        var displayCalendar = Calendar(identifier: .gregorian)
        displayCalendar.locale = AppStrings.resolvedLocale(for: locale)
        let symbols = displayCalendar.shortStandaloneWeekdaySymbols
        // Display Monday through Sunday so weekends read naturally ("Sat, Sun" / "周六、周日").
        let displayOrder = [1, 2, 3, 4, 5, 6, 0]
        let names = displayOrder.compactMap { bitIndex -> String? in
            guard (mask & (1 << bitIndex)) != 0, symbols.indices.contains(bitIndex) else {
                return nil
            }
            return symbols[bitIndex]
        }
        let separator = AppStrings.localized("task.recurrence.summary.weekdaySeparator", locale: locale)
        return names.joined(separator: separator)
    }

    private func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        return calendar
    }

    private func noonDate(for dayKey: String, in calendar: Calendar) -> Date? {
        guard let startOfDay = TaskRecurrenceDayKey.date(from: dayKey, timeZone: timeZone) else {
            return nil
        }
        return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: startOfDay)
    }

    private func lookbackStart(before target: Date, in calendar: Calendar) -> Date {
        switch cadence {
        case .daily:
            calendar.date(byAdding: .day, value: -interval, to: target) ?? target
        case .weekly:
            calendar.date(byAdding: .day, value: -(interval * 7 + 7), to: target) ?? target
        case .monthly:
            calendar.date(byAdding: .month, value: -(interval + 1), to: target) ?? target
        }
    }

    private func makeRecurrenceRule(calendar: Calendar) -> Calendar.RecurrenceRule {
        let frequency: Calendar.RecurrenceRule.Frequency = switch cadence {
        case .daily: .daily
        case .weekly: .weekly
        case .monthly: .monthly
        }
        let weekdays: [Calendar.RecurrenceRule.Weekday] = if cadence == .weekly, weekdayMask != 0 {
            Self.weekdays(for: weekdayMask)
        } else {
            []
        }
        return Calendar.RecurrenceRule(
            calendar: calendar,
            frequency: frequency,
            interval: interval,
            matchingPolicy: .previousTimePreservingSmallerComponents,
            weekdays: weekdays
        )
    }

    private static let allWeekdays: [Locale.Weekday] = [
        .sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday,
    ]

    private static func weekdays(for mask: Int) -> [Calendar.RecurrenceRule.Weekday] {
        allWeekdays.enumerated().compactMap { bitIndex, weekday in
            (mask & (1 << bitIndex)) != 0 ? .every(weekday) : nil
        }
    }
}

/// Read-only recurrence state of a template task for pages.
nonisolated struct TaskRecurrenceSummary: Equatable, Sendable {
    let summaryText: String
    let isEnabled: Bool
    let latestOccurrenceTaskID: UUID?
    let isLatestOccurrenceSkipped: Bool
    let nextOccurrenceDayKey: String?
    let nextOccurrenceDate: Date?
}
