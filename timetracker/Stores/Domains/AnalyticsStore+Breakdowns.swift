import Foundation

nonisolated extension AnalyticsStore {
    func overview(
        items: [AnalyticsBoundedSegment],
        completedFocusRoundCount: Int? = nil
    ) -> AnalyticsOverview {
        let gross = items.reduce(0) { $0 + $1.durationSeconds }
        let intervals = items.map(\.interval)
        let wall = TimeAggregationService.mergeOverlappingIntervals(intervals).reduce(0) {
            $0 + Int($1.end.timeIntervalSince($1.start))
        }
        let focusItems = items.filter { $0.segment.source == .pomodoro }

        return AnalyticsOverview(
            grossSeconds: gross,
            wallSeconds: wall,
            overlapSeconds: max(0, gross - wall),
            pomodoroCount: completedFocusRoundCount ?? focusItems.filter { item in
                guard let endedAt = item.segment.endedAt else { return false }
                return endedAt > item.interval.start && endedAt <= item.interval.end
            }.count
        )
    }

    /// Focus-round completion is an event, so an event exactly at the selected
    /// period's start belongs to that period even if the segment's duration
    /// clips to zero there.
    func completedFocusRoundSegmentIDs(
        in segments: [AnalyticsSegmentRecord],
        period: DateInterval,
        evaluatedAt cutoff: Date,
        cancelledPomodoroSessionIDs: Set<UUID> = []
    ) -> [UUID] {
        segments.filter { segment in
            AnalyticsFocusRoundPolicy.isCompleted(
                segment: segment,
                period: period,
                evaluatedAt: cutoff,
                cancelledPomodoroSessionIDs: cancelledPomodoroSessionIDs
            )
        }
        .sorted { lhs, rhs in
            let lhsEnd = lhs.endedAt ?? period.start
            let rhsEnd = rhs.endedAt ?? period.start
            if lhsEnd != rhsEnd {
                return lhsEnd > rhsEnd
            }
            if lhs.startedAt != rhs.startedAt {
                return lhs.startedAt > rhs.startedAt
            }
            return lhs.id < rhs.id
        }
        .map(\.id)
    }

    func boundedSegments(
        _ segments: [AnalyticsSegmentRecord],
        in interval: DateInterval,
        now: Date
    ) -> [AnalyticsBoundedSegment] {
        segments.compactMap { segment in
            guard let clipped = TrackedTimePolicy.interval(
                startedAt: segment.startedAt,
                endedAt: segment.endedAt,
                now: now,
                clippedTo: interval
            ) else {
                return nil
            }
            return AnalyticsBoundedSegment(
                segment: segment,
                interval: clipped
            )
        }
    }

    /// One point for every day of the interval that has begun.
    func dailyBreakdown(
        segments: [AnalyticsSegmentRecord],
        range: AnalyticsRange,
        interval: DateInterval,
        evaluatedAt cutoff: Date,
        calendar: Calendar
    ) -> [DailyAnalyticsPoint] {
        days(in: interval, calendar: calendar)
            .filter { $0.start < max(cutoff, interval.start) }
            .map { day in
                let overview = overview(items: boundedSegments(segments, in: day, now: cutoff))
                return DailyAnalyticsPoint(
                    date: day.start,
                    grossSeconds: overview.grossSeconds,
                    wallSeconds: overview.wallSeconds,
                    label: dayLabel(for: day.start, range: range, calendar: calendar)
                )
            }
    }

    private func days(in interval: DateInterval, calendar: Calendar) -> [DateInterval] {
        var days: [DateInterval] = []
        var start = interval.start
        while start < interval.end, let day = calendar.dateInterval(of: .day, for: start) {
            days.append(DateInterval(start: start, end: min(day.end, interval.end)))
            start = day.end
        }
        return days
    }

    private func dayLabel(for date: Date, range: AnalyticsRange, calendar: Calendar) -> String {
        switch range {
        case .today:
            return DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
        case .week:
            let weekday = calendar.shortWeekdaySymbols[calendar.component(.weekday, from: date) - 1]
            return "\(weekday) \(calendar.component(.day, from: date))"
        case .month:
            return "\(calendar.component(.day, from: date))"
        }
    }
}

nonisolated struct AnalyticsBoundedSegment {
    let segment: AnalyticsSegmentRecord
    let interval: DateInterval

    var durationSeconds: Int {
        max(0, Int(interval.end.timeIntervalSince(interval.start)))
    }
}

nonisolated enum AnalyticsFocusRoundPolicy {
    static func isCompleted(
        segment: AnalyticsSegmentRecord,
        period: DateInterval,
        evaluatedAt cutoff: Date,
        cancelledPomodoroSessionIDs: Set<UUID>
    ) -> Bool {
        guard segment.source == .pomodoro,
              cancelledPomodoroSessionIDs.contains(segment.sessionID) == false,
              let endedAt = segment.endedAt,
              endedAt > segment.startedAt
        else {
            return false
        }
        return endedAt >= period.start &&
            endedAt < period.end &&
            endedAt <= cutoff
    }
}
