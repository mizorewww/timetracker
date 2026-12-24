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
                secondsByHour[hour][item.segment.dailyTaskID, default: 0] += DateInterval(start: cursor, end: end).wholeSeconds
                cursor = end
            }
        }
        // Every bar has the tasks in the same order, the longest of the day first.
        let totalByTaskID = secondsByHour.reduce(into: [:]) { $0.merge($1, uniquingKeysWith: +) }
        let rankedTaskIDs = totalByTaskID.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
        return secondsByHour.enumerated().map { hour, secondsByTaskID in
            let slices = rankedTaskIDs.compactMap { taskID -> HourTaskSlice? in
                guard let seconds = secondsByTaskID[taskID], seconds > 0 else { return nil }
                let task = input.taskByID[taskID]
                return HourTaskSlice(
                    taskID: taskID,
                    title: input.title(ofTask: taskID),
                    colorHex: TaskVisualPresentation(iconName: nil, colorHex: task?.colorHex).colorHex,
                    seconds: seconds
                )
            }
            return HourTaskActivity(hour: hour, slices: slices)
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
                visual: TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex),
                recordEnd: segment.endedAt,
                interval: item.interval,
                day: input.period
            )
        })
    }
}
