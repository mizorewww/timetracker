import Foundation

/// Today's totals and timeline.
struct TodaySnapshot {
    let metrics: TrackedTimeTotals
    let timeline: AnalyticsTimelineSnapshot
    /// Timeline entries newest first, for the rows under the chart.
    let rows: [AnalyticsTimelineEntry]
    let segmentByID: [UUID: TimeSegment]
    /// A timer is running or a today segment ends in the future, so the
    /// page changes every minute.
    let isLive: Bool
}

struct WeeklyGrossTimeSnapshot {
    let interval: DateInterval
    let daily: [DailyAnalyticsPoint]

    var totalGrossSeconds: Int {
        daily.reduce(0) { $0 + $1.grossSeconds }
    }

    var totalWallSeconds: Int {
        daily.reduce(0) { $0 + $1.wallSeconds }
    }

    var hasTrackedTime: Bool {
        daily.contains { $0.grossSeconds > 0 }
    }
}

extension TimeTrackerStore {
    /// Every pinned task, filled up to `limit` with suggestions.
    func quickStartTasks(limit: Int) -> [TaskNode] {
        // Changes of the ledger and of a task in place publish only these.
        _ = analyticsRevision
        _ = taskReadModelRevision
        let pinned = quickStartTaskIDs
            .compactMap { task(for: $0) }
            .filter(isTaskAvailableForTracking)
            .deduplicatedByID()
        return pinned + frequentRecentTasks(
            excluding: Set(pinned.map(\.id)), limit: max(0, limit - pinned.count)
        )
    }

    func todaySnapshot(now: Date, calendar: Calendar = .current) -> TodaySnapshot {
        _ = analyticsRevision
        _ = taskReadModelRevision
        let dayInterval = calendar.dateInterval(of: .day, for: now)
            ?? DateInterval(start: calendar.startOfDay(for: now), duration: 86400)
        let segments = visibleSegments(overlapping: dayInterval, now: now)
        let timeline = AnalyticsTimelineSnapshot(entries: segments.compactMap { segment in
            guard let interval = TrackedTimePolicy.interval(
                startedAt: segment.startedAt, endedAt: segment.endedAt, now: now, clippedTo: dayInterval
            ) else { return nil }
            let task = task(for: segment.taskID)
            return AnalyticsTimelineEntry(
                id: segment.id,
                taskID: segment.taskID,
                title: displayTitle(for: segment),
                visual: TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex),
                recordEnd: segment.endedAt,
                interval: interval,
                day: dayInterval
            )
        })
        return TodaySnapshot(
            metrics: analyticsDomainStore.totals(of: analyticsDomainStore.boundedSegments(
                segments.map(analyticsRecord), in: dayInterval, now: now
            )),
            timeline: timeline,
            rows: timeline.entries.reversed(),
            segmentByID: segments.latestByID(),
            isLive: activeSegments.isEmpty == false || segments.contains { segment in
                segment.endedAt.map { $0 > now } ?? true
            }
        )
    }

    func weeklyGrossTimeSnapshot(
        now: Date,
        calendar: Calendar = .current
    ) -> WeeklyGrossTimeSnapshot {
        _ = analyticsRevision
        let evaluation = AnalyticsRange.week.evaluation(
            referenceDate: now,
            liveNow: now,
            calendar: calendar
        )
        let interval = evaluation.interval
        guard interval.duration > 0 else {
            return WeeklyGrossTimeSnapshot(interval: interval, daily: [])
        }
        let segments = visibleSegments(
            overlapping: interval,
            now: interval.end
        )
        let daily = analyticsDomainStore.dailyBreakdown(
            segments: segments.map(analyticsRecord),
            range: .week,
            interval: interval,
            evaluatedAt: evaluation.cutoff,
            calendar: calendar
        )
        return WeeklyGrossTimeSnapshot(interval: interval, daily: daily)
    }
}
