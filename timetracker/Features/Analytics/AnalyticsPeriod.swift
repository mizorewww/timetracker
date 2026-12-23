import Foundation

enum AnalyticsPeriodText {
    /// "Wed, Dec 23", "Dec 21 – 27" or "December 2026"; the year only where it
    /// is not the current one.
    static func title(
        for range: AnalyticsRange,
        date: Date,
        liveNow: Date,
        calendar: Calendar = .current
    ) -> String {
        let locale = calendar.locale ?? .current
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let isThisYear = calendar.isDate(date, equalTo: liveNow, toGranularity: .year)
        switch range {
        case .today:
            let day = style.month().day().weekday()
            return date.formatted(isThisYear ? day : day.year())
        case .week:
            guard let week = range.interval(containing: date, calendar: calendar) else { return "" }
            let days = Date.IntervalFormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month().day()
            // The interval ends as the next week begins.
            return (week.start ..< week.end.addingTimeInterval(-1)).formatted(isThisYear ? days : days.year())
        case .month:
            return date.formatted(style.month(.wide).year())
        }
    }
}

enum AnalyticsPeriodNavigation {
    static func date(
        byMoving value: Int,
        range: AnalyticsRange,
        referenceDate: Date,
        liveNow: Date,
        monthAnchor: inout AnalyticsMonthNavigationAnchor?,
        calendar: Calendar = .current
    ) -> Date {
        guard range == .month else {
            monthAnchor = nil
            let next = range.date(byAdding: value, to: referenceDate, calendar: calendar)
                ?? referenceDate
            return min(next, liveNow)
        }

        let anchor = monthAnchor
            ?? AnalyticsMonthNavigationAnchor(referenceDate: referenceDate, calendar: calendar)
        monthAnchor = anchor

        guard let targetMonthStart = range.date(
                  byAdding: value,
                  to: referenceDate,
                  calendar: calendar
              ),
              let targetMonth = range.interval(
                  containing: targetMonthStart,
                  calendar: calendar
              ),
              let currentMonth = range.interval(containing: liveNow, calendar: calendar)
        else {
            return min(referenceDate, liveNow)
        }

        guard targetMonth.start < currentMonth.start else {
            monthAnchor = nil
            return liveNow
        }

        let next = anchor.date(in: targetMonth, calendar: calendar) ?? targetMonth.start
        return min(next, liveNow)
    }
}

nonisolated struct AnalyticsMonthNavigationAnchor: Hashable, Sendable {
    let day: Int
    let hour: Int
    let minute: Int
    let second: Int

    init(referenceDate: Date, calendar: Calendar) {
        let components = calendar.dateComponents(
            [.day, .hour, .minute, .second],
            from: referenceDate
        )
        day = components.day ?? 1
        hour = components.hour ?? 0
        minute = components.minute ?? 0
        second = components.second ?? 0
    }

    func date(in month: DateInterval, calendar: Calendar) -> Date? {
        guard let validDays = calendar.range(of: .day, in: .month, for: month.start) else {
            return nil
        }
        // Clamp only this destination; retaining `day` lets a later, longer
        // month recover the original selection (Jan 31 → Feb 28 → Mar 31).
        let clampedDay = min(max(day, validDays.lowerBound), validDays.upperBound - 1)
        guard let targetDay = calendar.date(
                  byAdding: .day,
                  value: clampedDay - validDays.lowerBound,
                  to: month.start
              ),
              let anchoredDate = calendar.date(
                  bySettingHour: hour,
                  minute: minute,
                  second: second,
                  of: targetDay,
                  matchingPolicy: .nextTimePreservingSmallerComponents,
                  repeatedTimePolicy: .first,
                  direction: .forward
              ),
              month.contains(anchoredDate)
        else {
            return nil
        }
        return anchoredDate
    }
}

nonisolated struct AnalyticsSnapshotRequest: Hashable, Sendable {
    let range: AnalyticsRange
    let evaluationKey: AnalyticsEvaluationCacheKey
    let revision: UInt

    init(
        range: AnalyticsRange,
        evaluation: AnalyticsPeriodEvaluation,
        revision: UInt,
        liveRefreshBucket: Int?,
        calendar: Calendar = .current
    ) {
        self.range = range
        evaluationKey = AnalyticsEvaluationCacheKey(
            evaluation: evaluation,
            liveRefreshBucket: liveRefreshBucket,
            calendar: calendar
        )
        self.revision = revision
    }

    /// A snapshot can remain visible only while the selected calendar period
    /// itself is unchanged. Revisions and live buckets may advance within that
    /// period, but a range or interval change must never present old metrics
    /// under the newly selected controls.
    func canRemainVisible(whileLoading request: AnalyticsSnapshotRequest) -> Bool {
        range == request.range && evaluationKey.interval == request.evaluationKey.interval
    }
}

struct TaskAnalyticsSnapshotRequest: Hashable {
    let taskID: UUID
    let taskIDs: Set<UUID>
    let range: AnalyticsRange
    let evaluationKey: AnalyticsEvaluationCacheKey
    let revision: UInt

    var liveRefreshBucket: Int? {
        evaluationKey.liveRefreshBucket
    }

    init(
        taskID: UUID,
        taskIDs: Set<UUID>,
        range: AnalyticsRange,
        evaluation: AnalyticsPeriodEvaluation,
        revision: UInt,
        liveRefreshBucket: Int?,
        calendar: Calendar = .current
    ) {
        self.taskID = taskID
        self.taskIDs = taskIDs
        self.range = range
        evaluationKey = AnalyticsEvaluationCacheKey(
            evaluation: evaluation,
            liveRefreshBucket: liveRefreshBucket,
            calendar: calendar
        )
        self.revision = revision
    }

    /// Keep the current task evidence in place while its data revision or live
    /// minute advances. A different task, range, or calendar interval must load
    /// before it replaces the visible snapshot.
    func canRemainVisible(whileLoading request: TaskAnalyticsSnapshotRequest) -> Bool {
        taskID == request.taskID
            && range == request.range
            && evaluationKey.interval == request.evaluationKey.interval
    }
}
