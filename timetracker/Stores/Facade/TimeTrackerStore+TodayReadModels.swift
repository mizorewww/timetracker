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
        daySnapshot(for: now, now: now, calendar: calendar)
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

    /// End time and optional note of the most recent ended session for this task.
    func lastStopped(forTaskID taskID: UUID) -> (endedAt: Date, note: String?)? {
        _ = analyticsRevision
        let latest = ledgerDomainStore.readableSnapshots(forTaskID: taskID)
            .compactMap { snapshot -> (endedAt: Date, sessionID: UUID)? in
                guard let endedAt = snapshot.endedAt else { return nil }
                return (endedAt, snapshot.sessionID)
            }
            .max { $0.endedAt < $1.endedAt }
        guard let latest else { return nil }
        return (latest.endedAt, UserText.note(ledgerDomainStore.session(for: latest.sessionID)?.note))
    }
}
