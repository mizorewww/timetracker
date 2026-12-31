import Foundation

/// One calendar day's totals and timeline.
struct TodaySnapshot {
    let metrics: TrackedTimeTotals
    let timeline: AnalyticsTimelineSnapshot
    /// Timeline entries newest first, for the rows under the chart.
    let rows: [AnalyticsTimelineEntry]
    let segmentByID: [UUID: TimeSegment]
    /// A timer is running or a segment on this day ends in the future, so the
    /// page changes every minute.
    let isLive: Bool
}

extension TimeTrackerStore {
    /// Every pinned task, filled up to `limit` with suggestions.
    func quickStartTasks(limit: Int) -> [TaskNode] {
        rankedSuggestedTasks(pinnedTaskIDs: quickStartTaskIDs, limit: limit)
    }

    func daySnapshot(
        for day: Date,
        now: Date,
        calendar: Calendar = .current
    ) -> TodaySnapshot {
        _ = analyticsRevision
        _ = taskReadModelRevision
        let dayInterval = calendar.dateInterval(of: .day, for: day)
            ?? DateInterval(start: calendar.startOfDay(for: day), duration: 86400)
        let segments = visibleSegments(overlapping: dayInterval, now: now)
        let timeline = AnalyticsTimelineSnapshot(entries: segments.compactMap { segment in
            guard let interval = TrackedTimePolicy.interval(
                startedAt: segment.startedAt, endedAt: segment.endedAt, now: now, clippedTo: dayInterval
            ) else { return nil }
            let display = display(for: segment)
            return AnalyticsTimelineEntry(
                id: segment.id,
                taskID: segment.taskID,
                title: display.title,
                visual: display.visual,
                recordEnd: segment.endedAt,
                interval: interval,
                day: dayInterval
            )
        })
        let isToday = calendar.isDate(day, inSameDayAs: now)
        return TodaySnapshot(
            metrics: analyticsDomainStore.totals(of: analyticsDomainStore.boundedSegments(
                segments.map(analyticsRecord), in: dayInterval, now: now
            )),
            timeline: timeline,
            rows: timeline.entries.reversed(),
            segmentByID: segments.latestByID(),
            isLive: (isToday && activeSegments.isEmpty == false) || segments.contains { segment in
                segment.endedAt.map { $0 > now } ?? true
            }
        )
    }

    /// When the task was stopped last, and the last note written on stopping it, then or before.
    /// A repeating one goes on where any of its days stopped.
    func lastStopped(forTaskID taskID: UUID) -> (endedAt: Date, note: String?)? {
        _ = analyticsRevision
        let ended = taskDomainStore.recurrence.tasks(ofAllDaysUpTo: taskID)
            .flatMap(ledgerDomainStore.readableSnapshots(forTaskID:))
            .compactMap { snapshot in snapshot.endedAt.map { (endedAt: $0, sessionID: snapshot.sessionID) } }
            .sorted { $0.endedAt > $1.endedAt }
        guard let latest = ended.first else { return nil }
        return (latest.endedAt, ended.lazy.compactMap { [ledgerDomainStore] in
            UserText.note(ledgerDomainStore.session(for: $0.sessionID)?.note)
        }.first)
    }
}
