import Foundation

/// What only a single day shows: its hours and its records.
nonisolated extension AnalyticsStore {
    func hourlyActivity(
        items: [AnalyticsBoundedSegment],
        tasks: [AnalyticsTaskRecord],
        sessions: [AnalyticsSessionRecord],
        calendar: Calendar
    ) -> [HourTaskActivity] {
        var secondsByHour = Array(repeating: [UUID: Int](), count: 24)
        for item in items {
            var cursor = item.interval.start
            while cursor < item.interval.end {
                let hourEnd = calendar.dateInterval(of: .hour, for: cursor)?.end ?? item.interval.end
                let end = min(hourEnd, item.interval.end)
                let hour = calendar.component(.hour, from: cursor)
                secondsByHour[hour][item.segment.dailyTaskID, default: 0] += Int(end.timeIntervalSince(cursor))
                cursor = end
            }
        }
        let taskByID = tasks.latestByID()
        let fallbackTitles = AnalyticsSelectionPolicy.latestSessionTitleByTaskID(sessions: sessions)
        return secondsByHour.enumerated().map { hour, secondsByTaskID in
            let slices = secondsByTaskID.filter { $0.value > 0 }.map { taskID, seconds in
                let task = taskByID[taskID]
                return HourTaskSlice(
                    taskID: taskID,
                    title: task?.title ?? fallbackTitles[taskID] ?? AppStrings.localized("task.unavailable"),
                    colorHex: TaskVisualPresentation(iconName: nil, colorHex: task?.colorHex).colorHex,
                    seconds: seconds
                )
            }
            return HourTaskActivity(hour: hour, slices: slices.sorted { first, second in
                if first.seconds != second.seconds { return first.seconds > second.seconds }
                return first.title.localizedStandardCompare(second.title) == .orderedAscending
            })
        }
    }

    func timeline(
        items: [AnalyticsBoundedSegment],
        tasks: [AnalyticsTaskRecord],
        sessions: [AnalyticsSessionRecord],
        taskParentPathByID: [UUID: String],
        day: DateInterval
    ) -> AnalyticsTimelineSnapshot {
        let taskByID = tasks.latestByID()
        let sessionByID = sessions.latestByID()
        return AnalyticsTimelineSnapshot(entries: items.map { item in
            let segment = item.segment
            let task = taskByID[segment.taskID]
            return AnalyticsTimelineEntry(
                id: segment.id,
                taskID: segment.taskID,
                title: task?.title
                    ?? sessionByID[segment.sessionID]?.titleSnapshot
                    ?? AppStrings.localized("task.unavailable"),
                path: task == nil
                    ? AppStrings.localized("task.unavailable.path")
                    : taskParentPathByID[segment.taskID] ?? AppStrings.rootTask,
                visual: TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex),
                recordEnd: segment.endedAt,
                interval: item.interval,
                day: day
            )
        })
    }
}
