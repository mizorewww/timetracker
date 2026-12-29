import Foundation

nonisolated extension AnalyticsStore {
    /// Aggregates `input` off the main actor. The aggregation reads only
    /// value records, never the cache.
    @concurrent
    static func buildSnapshot(_ input: AnalyticsSnapshotInput) async -> AnalyticsSnapshot {
        AnalyticsStore().snapshot(input)
    }

    func snapshot(_ input: AnalyticsSnapshotInput) -> AnalyticsSnapshot {
        PerformanceSignpost.interval("Analytics snapshot generation") {
            let items = boundedSegments(input.segments, in: input.period, now: input.evaluatedAt)
            let focusRoundSegmentIDs = completedFocusRoundSegmentIDs(
                in: input.segments,
                period: input.period,
                evaluatedAt: input.evaluatedAt,
                cancelledPomodoroSessionIDs: input.cancelledPomodoroSessionIDs
            )
            let totals = totals(of: items)
            let overview = AnalyticsOverview(
                grossSeconds: totals.grossSeconds,
                wallSeconds: totals.wallSeconds,
                pomodoroCount: focusRoundSegmentIDs.count
            )
            let taskBreakdown = taskBreakdown(items: items, input: input)
            let comparison = comparison(
                segments: input.segments,
                range: input.range,
                currentInterval: input.period,
                evaluatedAt: input.evaluatedAt,
                calendar: input.calendar
            )
            let rhythm = rhythm(items: items, calendar: input.calendar)
            let quality = quality(items: items)
            let isDay = input.range == .today
            return AnalyticsSnapshot(
                range: input.range,
                overview: overview,
                comparison: comparison,
                rhythm: rhythm,
                quality: quality,
                insights: insights(
                    overview: overview,
                    comparison: comparison,
                    quality: quality,
                    taskBreakdown: taskBreakdown
                ),
                daily: dailyBreakdown(
                    segments: input.segments,
                    range: input.range,
                    interval: input.period,
                    evaluatedAt: input.evaluatedAt,
                    calendar: input.calendar
                ),
                todayActivity: isDay ? hourlyActivity(items: items, input: input) : [],
                timeline: isDay ? timeline(items: items, input: input) : AnalyticsTimelineSnapshot(entries: []),
                completedFocusRoundSegmentIDs: focusRoundSegmentIDs,
                taskBreakdown: taskBreakdown,
                rootBreakdown: rootBreakdown(items: items, input: input),
                categoryBreakdown: categoryBreakdown(items: items, input: input),
                overlaps: overlapSegments(items: items, input: input)
            )
        }
    }
}

nonisolated extension AnalyticsSnapshotInput {
    func display(ofTask taskID: UUID) -> TrackedTaskDisplay {
        let task = taskByID[taskID]
        return TrackedTaskDisplay.resolve(
            taskID: taskID,
            taskTitle: task?.title,
            parentPath: taskParentPathByID[taskID],
            iconName: task?.iconName,
            colorHex: task?.colorHex,
            titleSnapshot: recordedTitleByTaskID[taskID]
        )
    }

    /// A task that is gone keeps the name of its latest record.
    func title(ofTask taskID: UUID) -> String {
        display(ofTask: taskID).title
    }

    func rootTask(of taskID: UUID) -> AnalyticsTaskRecord? {
        var root = taskByID[taskID]
        while let parent = root?.parentID.flatMap({ taskByID[$0] }) { root = parent }
        return root
    }
}
