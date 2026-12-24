import Foundation

/// What only a single day shows: its hours and its records.
nonisolated extension AnalyticsStore {
    func hourlyActivity(
        items: [AnalyticsBoundedSegment],
        input: AnalyticsSnapshotInput
    ) -> [HourTaskActivity] {
        var secondsByHour = Array(repeating: [UUID: Int](), count: 24)
        for item in items {
            var cursor = item.interval.start
            while cursor < item.interval.end {
                let hourEnd = input.calendar.dateInterval(of: .hour, for: cursor)?.end ?? item.interval.end
                let end = min(hourEnd, item.interval.end)
                let hour = input.calendar.component(.hour, from: cursor)
                secondsByHour[hour][item.segment.dailyTaskID, default: 0] += Int(end.timeIntervalSince(cursor))
                cursor = end
            }
        }
        return secondsByHour.enumerated().map { hour, secondsByTaskID in
            let slices = secondsByTaskID.filter { $0.value > 0 }.map { taskID, seconds in
                let task = input.taskByID[taskID]
                return HourTaskSlice(
                    taskID: taskID,
                    title: input.title(ofTask: taskID),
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
        input: AnalyticsSnapshotInput
    ) -> AnalyticsTimelineSnapshot {
        AnalyticsTimelineSnapshot(entries: items.map { item in
            let segment = item.segment
            let task = input.taskByID[segment.taskID]
            return AnalyticsTimelineEntry(
                id: segment.id,
                taskID: segment.taskID,
                title: input.title(ofTask: segment.taskID),
                path: task == nil
                    ? AppStrings.localized("task.unavailable.path")
                    : input.taskParentPathByID[segment.taskID] ?? AppStrings.rootTask,
                visual: TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex),
                recordEnd: segment.endedAt,
                interval: item.interval,
                day: input.period
            )
        })
    }
}
