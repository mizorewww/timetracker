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

nonisolated struct TaskAnalyticsSnapshotRequest: Hashable, Sendable {
    let taskID: UUID
    let taskIDs: Set<UUID>
    let range: AnalyticsRange
    let evaluationKey: AnalyticsEvaluationCacheKey
    let revision: UInt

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
}
